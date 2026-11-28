#!/usr/bin/env bash
set -euo pipefail
umask 022

# migrate-llms — move the GGUF models from the LLMS volume root into LLMS/text/
# (the text/images split) and verify the llama-swap configuration afterwards.
#
# Usage:
#   migrate-llms.sh [--dry-run] [--fix] [--yes]
#
#   --dry-run  show what would be moved and which fragments are stale
#   --fix      rewrite the stale paths in place (backup first), re-scan
#   --yes      do not ask for confirmation (for non-interactive runs)
#
# Overridable variables: LLAMA_ROOT_DIR (default /share/Skylab/LLMS).
#
# Run it on SKYLAB after `update-nix` has created LLMS/text/ and installed the
# new fragments. The script never deletes model files: a collision with an
# existing file in text/ aborts instead.

LLAMA_ROOT_DIR="${LLAMA_ROOT_DIR:-/share/Skylab/LLMS}"
TEXT_DIR="$LLAMA_ROOT_DIR/text"
CONF_DIR="$LLAMA_ROOT_DIR/llama-swap.d"
BACKUP_DIR="$LLAMA_ROOT_DIR/.backup"
SERVICE_URL="${LLAMA_SWAP_URL:-http://127.0.0.1:9931}"

dry_run=false
fix=false
assume_yes=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) dry_run=true; shift ;;
    --fix) fix=true; shift ;;
    --yes | -y) assume_yes=true; shift ;;
    -h | --help) sed -n '5,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "❌ unknown option: $1 (try --help)" >&2; exit 2 ;;
  esac
done

die() {
  echo "❌ $*" >&2
  exit 1
}

say() {
  echo "   $*"
}

run() {
  if $dry_run; then
    echo "   would run: $*"
  else
    "$@"
  fi
}

confirm() {
  $assume_yes && return 0
  [[ -t 0 ]] || die "non-interactive shell: re-run with --yes to proceed"
  local reply
  read -r -p "   Continue? (y/N) " reply
  [[ $reply =~ ^[Yy]$ ]]
}

# ---------------------------------------------------------------------------
# 1. Preconditions
# ---------------------------------------------------------------------------
echo "🚚 Migrating the LLMS volume to the text/ + images/ layout"
say "Volume : $LLAMA_ROOT_DIR"
$dry_run && say "Mode   : dry run (nothing is modified)"

[[ -d "$LLAMA_ROOT_DIR" ]] || die "$LLAMA_ROOT_DIR does not exist (is MEDIAS mounted?)"
[[ -d "$TEXT_DIR" ]] || die "$TEXT_DIR does not exist - run 'update-nix' first"
[[ -d "$CONF_DIR" ]] || die "$CONF_DIR does not exist - run 'update-nix' first"

mounted_target="$(findmnt -n -o TARGET --target "$LLAMA_ROOT_DIR" 2>/dev/null || true)"
if [[ -z "$mounted_target" || "$mounted_target" == "/" ]]; then
  echo "⚠️  no dedicated mount covers $LLAMA_ROOT_DIR (MEDIAS/@llms not mounted?)"
  confirm || exit 1
fi

if [[ $EUID -ne 0 && ! -w "$TEXT_DIR" ]]; then
  die "$TEXT_DIR is not writable by $(id -un) - run as the owner of the volume"
fi

# ---------------------------------------------------------------------------
# 2. Move the models
# ---------------------------------------------------------------------------
mapfile -t models < <(find "$LLAMA_ROOT_DIR" -maxdepth 1 -type f -name '*.gguf' | sort)

echo
echo "📦 [1/3] Moving ${#models[@]} model file(s) into text/"
if [[ ${#models[@]} -eq 0 ]]; then
  say "nothing to move at the volume root"
else
  for src in "${models[@]}"; do
    base="$(basename "$src")"
    dst="$TEXT_DIR/$base"
    if [[ -e "$dst" ]]; then
      if cmp -s "$src" "$dst"; then
        say "duplicate, removing the root copy: $base"
        run rm -f -- "$src"
        continue
      fi
      die "$dst already exists and differs from $src - resolve it by hand"
    fi
    say "move $base"
    run mv -f -- "$src" "$dst"
    run chmod 0644 "$dst"
  done
fi

# ---------------------------------------------------------------------------
# 3. Repair the llama-swap fragments
# ---------------------------------------------------------------------------
echo
echo "🧾 [2/3] Checking the llama-swap fragments in llama-swap.d/"

if ! $dry_run; then
  mkdir -p "$BACKUP_DIR"
  stamp="$(date +%Y%m%d-%H%M%S)"
  backup="$BACKUP_DIR/llama-swap.d-$stamp.tar.gz"
  if tar -czf "$backup" -C "$LLAMA_ROOT_DIR" llama-swap.d 2>/dev/null; then
    say "backup: $backup"
  else
    say "⚠️  backup failed (continuing)"
  fi
fi

scan() {
  command -v llama-scan >/dev/null 2>&1 || return 0
  env LLAMA_MODELS_DIR="$TEXT_DIR" LLAMA_CONFIG_DIR="$CONF_DIR" llama-scan "$@"
}

scan_available=true
command -v llama-scan >/dev/null 2>&1 || scan_available=false

find_stale() {
  stale=()
  local frag path
  for frag in "$CONF_DIR"/*.y*ml; do
    [[ -e "$frag" ]] || continue
    while IFS= read -r path; do
      [[ -n "$path" ]] || continue
      [[ -e "$path" ]] || stale+=("$(basename "$frag")|$path")
    done < <(grep -v '^[[:space:]]*#' "$frag" \
      | grep -oE "$LLAMA_ROOT_DIR/[^\"[:space:],]*" | sort -u)
  done
}

# auto-*.yaml fragments are healed by llama-scan: it rewrites the `-m` path
# when the model file moved.
if $scan_available; then
  say "running llama-scan to rewrite moved paths"
  run scan --verbose
else
  say "⚠️  llama-scan not in PATH - skipped (auto fragments will keep old paths)"
fi

find_stale

if [[ ${#stale[@]} -eq 0 ]]; then
  say "all fragment paths resolve ✅"
else
  echo "⚠️  ${#stale[@]} stale path(s):"
  for entry in "${stale[@]}"; do
    say "  ${entry%%|*} → ${entry#*|}"
  done

  if $fix; then
    echo "🔧 rewriting stale paths to their new location under text/"
    for entry in "${stale[@]}"; do
      frag="$CONF_DIR/${entry%%|*}"
      old_path="${entry#*|}"
      base="$(basename "$old_path")"
      new_path="$TEXT_DIR/$base"
      [[ -e "$frag" ]] || continue
      if [[ ! -e "$new_path" ]]; then
        say "⚠️  cannot remap $old_path (no $base in text/) - edit $(basename "$frag") by hand"
        continue
      fi
      if $dry_run; then
        say "would rewrite $(basename "$frag"): $base"
      else
        escaped="${old_path//./\\.}"
        sed -i "s|$escaped|$new_path|g" "$frag"
        say "rewrote $(basename "$frag"): $base"
      fi
    done
    if ! $dry_run && $scan_available; then
      scan --verbose
    fi
    find_stale
  else
    echo
    echo "   Re-run with --fix to rewrite those paths in place (a backup of"
    echo "   llama-swap.d/ is taken first)."
  fi
fi

# ---------------------------------------------------------------------------
# 4. Validate
# ---------------------------------------------------------------------------
echo
echo "🔎 [3/3] Validating the configuration"

if command -v llama-swap >/dev/null 2>&1; then
  if llama-swap --validate --config-dir "$CONF_DIR" >/tmp/llama-swap-validate.out 2>&1; then
    say "llama-swap --validate: OK"
  else
    say "❌ llama-swap rejected the configuration:"
    sed 's/^/      /' /tmp/llama-swap-validate.out
    exit 1
  fi
else
  say "⚠️  llama-swap not in PATH - skipped validation"
fi

if $scan_available; then
  echo "   registered models:"
  scan list | sed 's/^/     /'
fi

# Every model in text/ should be referenced by at least one fragment.
missing=0
for model in "$TEXT_DIR"/*.gguf; do
  [[ -e "$model" ]] || continue
  grep -rqsF -- "$model" "$CONF_DIR" || {
    say "⚠️  not declared: $(basename "$model") (embedding model or ignored?)"
    missing=$((missing + 1))
  }
done
[[ $missing -eq 0 ]] || say "$missing model file(s) have no fragment - see .llama-ignore"

if curl -fsS --max-time 3 "$SERVICE_URL/v1/models" >/dev/null 2>&1; then
  echo "   llama-swap reports:"
  if command -v jq >/dev/null 2>&1; then
    curl -s "$SERVICE_URL/v1/models" | jq -r '.data[].id' | sed 's/^/     /'
  else
    curl -s "$SERVICE_URL/v1/models" | sed 's/^/     /'
  fi
else
  say "llama-swap is not answering on $SERVICE_URL (restart it to load the new units)"
fi

echo
if [[ ${#stale[@]} -gt 0 ]]; then
  echo "⚠️  Migration incomplete: ${#stale[@]} stale path(s) remain."
  echo "   Re-run with --fix, or edit the fragments listed above by hand."
  exit 1
fi
echo "✨ Migration complete."
echo
echo "Recommended next steps:"
echo "  sudo systemctl restart llama-swap.service"
echo "  curl -s $SERVICE_URL/v1/models | jq -r '.data[].id'"
echo "  llama-models"
