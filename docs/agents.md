# AI Coding Agents — OpenCode, Pi & Orca Remote Integration

## Overview

This document outlines the investigation, NixOS installation strategy, and step-by-step setup plan for running two AI coding agent harnesses on **SKYLAB** (`opencode` and `pi`), and controlling them remotely from machines on the local network (or via Netbird VPN) — either via **Orca** (`onorca.dev`) as an SSH Target or directly over an **SSH session**.

Both `opencode` and `pi` have built-in session management and persistence (allowing you to switch between or resume multiple sessions natively without needing a terminal multiplexer).

**Relevant module paths**:
- `flake.nix` — Flake inputs for `nixpkgs-unstable` (for OpenCode V2) and `pi` (upstream official flake).
- `modules/programs/agents.nix` — Declarative installation of `opencode`, `pi`, `agent-browser` (browser automation for the agents), supporting CLI tools (`ripgrep`, `fd`, `fzf`, `gh`), and `nix-ld` dynamic linker compatibility for Orca's remote server runtime.

### Architecture & Remote Control Matrix

| Tool / Mode | Role on SKYLAB | How Clients Connect (LAN / VPN) | Session Management |
|---|---|---|---|
| **OpenCode** | Agent harness (`opencode`) + per-user background server | 1. **Orca** (SSH Target)<br>2. **Direct SSH** (`ssh zipang@skylab`)<br>3. **Web UI / App** (`opencode pair` over SSH port forward) | Background server (`opencode service`) persists all sessions in `~/.local/share/opencode/opencode.db`; switch sessions inside the TUI or CLI |
| **Pi** | Terminal agent harness (`pi`) | 1. **Orca** (SSH Target — auto-setup, hooks, native chat)<br>2. **Direct SSH** (`ssh zipang@skylab`) | Saves sessions automatically per folder in `~/.pi/agent`; resume or switch via `pi --continue` or `/resume` |
| **Orca (SSH Target)** | Auto-deploys its own managed Node server (`orcad`) over SSH into `~/.orca` | Orca Desktop on client machines connects over SSH (`zipang@skylab`) | Remote PTY and structured chat sessions live on SKYLAB's managed Orca server and survive client disconnects/sleep |
| **agent-browser** | Browser automation CLI driven by any agent (`agent-browser open/snapshot/click`) against the system Chromium | Not a client-facing service: runs inside SKYLAB agent shells (SSH / Orca) | Per-`--session` background daemon, exits after 1 h idle; state in `~/.agent-browser` — see [Agent Browser Automation](./agent-browser.md) |

---

## Configuration Reference

Because AI agent harnesses evolve rapidly, we combine official NixOS 25.11 options with upstream flakes and `nixpkgs-unstable`:

- **NixOS 25.11 Options Search**:
  - [`programs.nix-ld`](https://search.nixos.org/options?channel=25.11&query=programs.nix-ld) — Runs unpatched dynamic binaries (required by Orca's auto-deployed `orcad` Node runtime and prebuilt native agent extensions on NixOS).
  - [`users.users.<name>.linger`](https://search.nixos.org/options?channel=25.11&query=users.users.%3Cname%3E.linger) — Keeps user background processes (OpenCode's background service and Orca's managed remote server) running after SSH logout.
  - [`services.openssh`](https://search.nixos.org/options?channel=25.11&query=services.openssh) — TCP forwarding and multiplexing settings for Orca SSH worktrees.
- **Upstream & Package References**:
  - **OpenCode**: [OpenCode V2 Docs](https://opencode.ai/v2/docs/) · [CLI & Sessions](https://opencode.ai/v2/docs/cli/commands/) · [Nixpkgs `opencode` package](https://github.com/NixOS/nixpkgs/blob/nixos-unstable/pkgs/by-name/op/opencode/package.nix)
  - **Pi**: [Pi Quickstart](https://pi.dev/docs/latest/quickstart) · [Official `earendil-works/pi` Flake (`stable`)](https://github.com/earendil-works/pi/blob/stable/flake.nix) · [Nixpkgs `pi-coding-agent` package](https://github.com/NixOS/nixpkgs/blob/nixos-unstable/pkgs/by-name/pi/pi-coding-agent/package.nix)
  - **Orca**: [Ways to Run Orca](https://www.onorca.dev/docs/ways-to-run) · [SSH Worktrees](https://www.onorca.dev/docs/ssh) · [Work on a Remote Machine over SSH](https://www.onorca.dev/docs/recipes/remote-worktrees)

---

## NixOS Installation Investigation: Which Process is Best Suited?

We evaluated four ways to install `opencode` and `pi` on SKYLAB (NixOS 25.11):

| Method | OpenCode | Pi (`pi-coding-agent`) | Verdict for SKYLAB |
|---|---|---|---|
| **1. `nixos-25.11` (Stable Nixpkgs)** | Ships legacy **v1.1.14**. Misses V2 architecture (`opencode service`, `opencode pair`, native Orca V2 hooks). | **Not packaged** in 25.11. | **Not recommended** (outdated / missing). |
| **2. `nixpkgs-unstable` + Upstream Flakes** | `nixpkgs-unstable` ships **OpenCode V2 (v2.1.x+)** with pre-hashed `node_modules` and `OPENCODE_DISABLE_AUTOUPDATE=true`. | Official `github:earendil-works/pi/stable` flake (and `nixpkgs-unstable` `pi-coding-agent` v1.4.0+) builds cleanly with `ripgrep` and `fd` wrapped. | **Recommended (Primary)**: 100% declarative, reproducible, in `/run/current-system/sw/bin` so both interactive SSH sessions and Orca's non-interactive SSH sessions always find `opencode` and `pi` in `PATH`. |
| **3. `devbox global`** | Pulls from Nixpkgs catalogs on demand (`devbox global add opencode`). | Can install via Nix flake reference (`devbox global add github:earendil-works/pi/stable`). | **Alternative** if you want to bump agent versions without running `nixos-rebuild`, but requires sourcing Devbox in non-interactive SSH shells for Orca to detect the CLIs. |
| **4. Imperative (`curl \| sh` or `npm -g`)** | Downloads dynamically linked Linux binaries that fail on NixOS without `nix-ld`. | Installs into `~/.pi` or npm prefix; breaks declarative state. | **Avoid** on NixOS. |

### Why `programs.nix-ld` is Mandatory for Orca SSH Targets on NixOS

When you connect Orca from a client machine to SKYLAB over SSH, Orca automatically sets up its own **Managed Orca Server** (`orcad`) on SKYLAB. It downloads a pinned, prebuilt standard Linux Node.js runtime and native PTY/file-watcher modules into your home directory.

On standard NixOS, dynamically linked prebuilt Linux binaries fail immediately with `ENOENT: no such file or directory` because `/lib64/ld-linux-x86-64.so.2` does not exist. Enabling `programs.nix-ld` in NixOS creates this compatibility shim and exposes standard libraries (`glibc`, `libstdc++`, `zlib`, `openssl`, `libxcb`), allowing Orca's managed SSH server and any prebuilt agent extensions to work out of the box without manual patching.

---

## Full Configuration Template

### 1. Flake Inputs (`flake.nix`)

Add `nixpkgs-unstable` and the official `pi` flake input so SKYLAB can pull V2 `opencode` and the latest stable `pi` while keeping the rest of the system on `nixos-25.11`:

```nix
{
  description = "SKYLAB Homelab NixOS Configuration";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-25.11";
    # Unstable channel for fast-moving AI agent harnesses (OpenCode V2)
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";

    # Official Pi coding agent flake (tracks latest stable release)
    pi.url = "github:earendil-works/pi/stable";

    sops-nix.url = "github:Mic92/sops-nix";
    snacks-nvim = { url = "github:folke/snacks.nvim"; flake = false; };
    copyparty.url = "github:9001/copyparty";
  };

  outputs = { self, nixpkgs, nixpkgs-unstable, pi, sops-nix, copyparty, ... }@inputs:
    let
      system = "x86_64-linux";
      pkgs-unstable = import nixpkgs-unstable {
        inherit system;
        config.allowUnfree = true;
        overlays = [
          # Workaround for the broken opencode 2.2.5 node_modules hash.
          # See the troubleshooting section for details.
          (final: prev:
            let
              brokenHash = "sha256-xfOVcw1+waLVNhFDwzOtzxrUSQEogvn88YomydOlhwc=";
            in
            {
              opencode =
                if prev.opencode.node_modules.outputHash == brokenHash
                then
                  prev.opencode.overrideAttrs (old: {
                    node_modules = old.node_modules.overrideAttrs {
                      outputHash = "sha256-prx9dX7kUvs/E3zopkaPk5LXh3xJAy5sZeum/W8L7cA=";
                    };
                  })
                else
                  prev.opencode;
            })
        ];
      };
    in {
      nixosConfigurations.SKYLAB = nixpkgs.lib.nixosSystem {
        inherit system;
        specialArgs = { inherit inputs pkgs-unstable; };
        modules = [
          sops-nix.nixosModules.sops
          copyparty.nixosModules.default
          ./hosts/SKYLAB/configuration.nix
        ];
      };
    };
}
```

### 2. Agent Harnesses & Orca Compatibility Module (`modules/programs/agents.nix`)

Create `modules/programs/agents.nix` and import it in `hosts/SKYLAB/configuration.nix`:

```nix
{ config, pkgs, pkgs-unstable, inputs, ... }:

{
  # 1. Install OpenCode V2, Pi, and required search/git helpers system-wide.
  # Putting them in environment.systemPackages places them in /run/current-system/sw/bin,
  # ensuring Orca's non-interactive SSH sessions discover them automatically.
  environment.systemPackages = [
    # OpenCode V2 from nixpkgs-unstable
    pkgs-unstable.opencode

    # Pi coding agent from official upstream flake
    # (Alternative: pkgs-unstable.pi-coding-agent)
    inputs.pi.packages.${pkgs.stdenv.hostPlatform.system}.default

    # Essential CLI tools used by OpenCode, Pi, and Orca worktrees
    pkgs.git
    pkgs.gh          # GitHub CLI (used by Orca for PRs, issues, and checks)
    pkgs.ripgrep     # Fast code search
    pkgs.fd          # Fast file finder
    pkgs.fzf         # Fuzzy finder
    pkgs.jq          # JSON processor for CLI scripting
  ];

  # 2. Enable nix-ld so Orca's auto-deployed Managed Server (orcad / pinned Node.js)
  # and prebuilt native agent extensions (.node binaries) run seamlessly on NixOS.
  programs.nix-ld = {
    enable = true;
    libraries = with pkgs; [
      stdenv.cc.cc
      zlib
      zstd
      openssl
      curl
      libxcb
      util-linux
      icu
    ];
  };

  # 3. Keep user background services (OpenCode background daemon & Orca's managed SSH server)
  # alive after SSH disconnect.
  users.users.${config.server.mainUser}.linger = true;

  # 4. Ensure OpenSSH allows port forwarding and multiplexing (required by Orca SSH targets)
  services.openssh.settings = {
    AllowTcpForwarding = "yes";
    MaxSessions = 20; # Orca multiplexes several channels over one SSH connection
  };
}
```

---

## Operational Guides

### 1. Authenticating OpenCode and Pi on SKYLAB

**Important**: Remote sessions (both direct SSH and Orca SSH worktrees) use **SKYLAB's** credentials and environment, not your client laptop's credentials. Log in once on SKYLAB over SSH:

#### Authenticate OpenCode
```bash
ssh zipang@skylab

# Interactive provider login (Anthropic, OpenAI, OpenRouter, Google, etc.)
opencode auth login

# Verify configured providers
opencode auth list
```
*(Credentials are stored in `~/.local/share/opencode/auth.json`, and global settings live in `~/.config/opencode/opencode.json`.)*

#### Authenticate Pi
```bash
ssh zipang@skylab

# Start Pi in any directory and run the built-in login command
pi
# Inside Pi TUI:
/login
/model
```
*(Pi stores credentials in `~/.pi/agent/auth.json` and user configuration in `~/.pi/agent/settings.json`.)*

---

### 2. Controlling SKYLAB Agents Remotely via Orca (SSH Target)

Orca (`onorca.dev`) supports both **OpenCode** and **Pi** natively out of the box (with auto-setup, status reporting, and structured native chat). Using **SSH Target** mode, the Orca desktop app runs on your local machine while repositories, git worktrees, terminals, `opencode`, and `pi` execute on SKYLAB.

1. **Verify SSH access** from your client machine:
   ```bash
   ssh zipang@skylab
   ```
2. **Add SKYLAB as an SSH Target in Orca** (on your client machine):
   - Open **Orca → Settings → SSH → Add Target**.
   - Pick `skylab` from the **OpenSSH config** picker (or enter Host: `skylab` / LAN IP / Netbird IP `100.64.x.y`, User: `zipang`, Port: `22`).
   - Click **Test** to verify connectivity, then **Save**.
   - *First connect*: Orca automatically sets up its **Managed Orca Server** on SKYLAB (powered by `programs.nix-ld`).
3. **Create a Remote Worktree & Launch Agents**:
   - Add a repository in Orca (selecting the `skylab` SSH target as its location) or create a new worktree and select `skylab` under **Run on**.
   - Open a new Agent tab in that worktree and select **OpenCode** or **Pi** from the agent picker.
   - **Disconnect survival**: Closing the Orca app or putting your laptop to sleep does **not** kill your remote sessions. They continue running on SKYLAB's managed Orca server (`users.users.zipang.linger = true`), and Orca reattaches to your live tabs and scrollback when you reconnect.

---

### 3. Accessing OpenCode & Pi Directly over SSH

When you want to use `opencode` or `pi` directly from a terminal on any LAN machine without Orca, simply connect via SSH and use each agent's built-in session management:

#### Using OpenCode over SSH
```bash
ssh zipang@skylab
cd ~/homeserver

# Launch the TUI (automatically connects to your user's shared background server)
opencode

# Or list and manage existing sessions from the CLI:
opencode session list

# Continue the most recent session directly from the CLI or Mini UI:
opencode mini --continue
```

If you also want to open OpenCode's built-in Web UI in your local browser over SSH:
```bash
# Forward OpenCode's default localhost port (49374) and generate a one-time login link:
ssh -L 49374:127.0.0.1:49374 zipang@skylab "opencode pair"
```

#### Using Pi over SSH
```bash
ssh zipang@skylab
cd ~/homeserver

# Start a new Pi session in the current folder
pi

# Or resume the most recent session for this folder:
pi --continue

# Inside Pi, switch between any saved sessions at any time:
/resume
```

---

### 4. Local llama.cpp Provider (llama-swap)

OpenCode on SKYLAB can use the local `llama-swap` instance as an
OpenAI-compatible provider, in addition to the cloud providers. It is declared
in the **user-global** config, so every project sees it without a NixOS rebuild:

```text
~/.config/opencode/opencode.json
```

```jsonc
{
  "$schema": "https://opencode.ai/config.json",
  "providers": {
    "llama-swap": {
      "name": "llama-swap (SKYLAB)",
      "package": "@opencode/ai/providers/openai-compatible",
      "settings": {
        "baseURL": "http://127.0.0.1:9931/v1",
        // llama-swap blocks up to healthCheckTimeout (300 s) while a cold
        // model loads; stay above it or the first request times out.
        "headerTimeout": 360000
      },
      "models": {
        "qwen3.5-4b-3d-coder": {
          "name": "Qwen3.5 4B 3D Coder (local)",
          // Thinking mode wastes tokens on a 4B; disable it per request.
          "body": { "chat_template_kwargs": { "enable_thinking": false } },
          "capabilities": { "tools": true, "input": ["text", "image"], "output": ["text"] },
          "limit": { "context": 32768, "output": 8192 }
        },
        "qwen3.5-2b": {
          "name": "Qwen3.5 2B vision (local)",
          "body": { "chat_template_kwargs": { "enable_thinking": false } },
          "capabilities": { "tools": true, "input": ["text", "image"], "output": ["text"] },
          "limit": { "context": 8192, "output": 4096 }
        },
        "minicpm-v-4.5": {
          "name": "MiniCPM-V 4.5 8B OCR (local)",
          "capabilities": { "tools": false, "input": ["text", "image"], "output": ["text"] },
          "limit": { "context": 8192, "output": 2048 }
        },
        "paddleocr-vl-1.6": {
          "name": "PaddleOCR-VL 1.6 (local)",
          // OCR-only model: it ignores the agent prompt and repeats itself.
          // Kept for the llama-swap UI/API, hidden from /models.
          "disabled": true,
          "capabilities": { "tools": false, "input": ["text", "image"], "output": ["text"] },
          "limit": { "context": 8192, "output": 2048 }
        },
        "qwen2.5-vl-7b": {
          "name": "Qwen2.5-VL 7B OCR (local)",
          "capabilities": { "tools": false, "input": ["text", "image"], "output": ["text"] },
          "limit": { "context": 8192, "output": 2048 }
        },
        "qwen3-vl-4b": {
          "name": "Qwen3-VL 4B OCR (local)",
          "capabilities": { "tools": false, "input": ["text", "image"], "output": ["text"] },
          "limit": { "context": 8192, "output": 2048 }
        }
      }
    }
  },
  "agents": {
    "ocr": {
      "description": "Transcribe text from an image with the local Qwen3-VL model",
      "mode": "primary",
      "model": "llama-swap/qwen3-vl-4b",
      // A non-empty system prompt REPLACES OpenCode's base prompt for this
      // agent, so the request stays small even on an 8k-context model.
      "system": "You are an OCR and image-reading engine. Answer only from what is visible in the image. Output plain text, no preamble.",
      "permissions": [
        { "action": "read", "resource": "*", "effect": "deny" },
        { "action": "edit", "resource": "*", "effect": "deny" },
        { "action": "shell", "resource": "*", "effect": "deny" },
        { "action": "webfetch", "resource": "*", "effect": "deny" },
        { "action": "websearch", "resource": "*", "effect": "deny" },
        { "action": "subagent", "resource": "*", "effect": "deny" }
      ]
    }
  }
}
```

Only the **curated** fragments are exposed (see [llama-cpp](./llama-cpp.md)):
same GGUF, but with explicit `--mmproj`, `--temp 0` and a deliberate GPU/CPU
split. The `auto-*` fragments used to register a second, broken copy of each
OCR model (two of them without a projector), so their source files are listed in
`llama-swap.d/.llama-ignore` and the duplicate fragments were deleted.

| `llama-swap/...` model | Context | Tools | Vision | Notes |
| --- | --- | --- | --- | --- |
| `qwen3.5-4b-3d-coder` | 32 768 | ✅ | ✅ | Best local coding model, ~33 tok/s |
| `qwen3.5-2b` | 8 192 | ✅ | ✅ | Small/fast, ~65 tok/s |
| `minicpm-v-4.5` | 8 192 | ❌ | ✅ | OCR FR/EN, CPU-only (~3 min cold) |
| `paddleocr-vl-1.6` | 8 192 | ❌ | ✅ | **Hidden**: OCR-only, use `OCR:` through the API |
| `qwen2.5-vl-7b` | 8 192 | ❌ | ✅ | OCR FR/EN, CPU-only (~1 min cold) |
| `qwen3-vl-4b` | 8 192 | ❌ | ✅ | OCR FR/EN, GPU |

**Minimum context is 8 192.** OpenCode's system prompt plus tool definitions is
already ~3 000 tokens: with a 4 096-token window the first question overflows,
llama-server answers `400`, and OpenCode fails with `The compaction request
cannot be reduced further without losing the latest exchange or checkpoint`.
The curated OCR fragments therefore run at `--ctx-size 8192` (qwen3-vl-4b adds
`-ctk q8_0 -ctv q8_0` to keep its KV cache inside 4 GiB of VRAM).

**There is no per-model way to drop the base prompt**, but an agent's `system`
value *replaces* it (see the `ocr` agent above). That is the supported way to
give a small local model only the context it needs: the `ocr` agent sends one
sentence instead of the full coding prompt, and denies every tool. Use it by
selecting **ocr** in the agent picker and attaching the image, or:

```bash
opencode run --agent ocr -f facture.png "Transcribe the text in this image"
```

`paddleocr-vl-1.6` stays `disabled`: it is an OCR-only model that understands a
bare `OCR:` prompt (it transcribes images perfectly through llama-swap's API)
but repeats or garbles anything OpenCode adds to the conversation. It remains
available in the llama-swap UI/API.

An OCR **subagent** does not work: subagent prompts are text-only (no image
attachment), and the local vision models do not reliably call the `read` tool
to load an image path themselves. Attach the image to a primary `ocr` session
instead.

Constraints to keep in mind:

- **One model at a time** (4 GiB of VRAM, `globalTTL: 900`): two local models in
  the same session (for example main agent + subagent, or OCR + coder) make
  llama-swap unload/reload between calls. Pick a single local model per session.
- The default OpenCode model is intentionally **not** changed; local models are
  selected with `/models` or `--model`.
- These are 2–4B models: fine for OCR, image questions and light coding tasks,
  not a replacement for a cloud coding model.

#### Selecting a local model

```bash
# List what OpenCode discovered
opencode models | grep '^llama-swap/'

# One-shot run
opencode run --model llama-swap/qwen3.5-4b-3d-coder "Summarise this repo"

# In the TUI: /models, then pick llama-swap/...
```

#### Verifying the provider

```bash
# llama-swap itself (6 curated models only)
curl -s http://127.0.0.1:9931/v1/models | jq -r '.data[].id'

# Config valid after an edit
llama-swap --validate --config-dir /share/Skylab/LLMS/llama-swap.d

# Auto-registration sees only the two non-curated models
sudo systemctl start llama-scan.service
journalctl -u llama-scan.service -n 20 --no-pager

# Tool round-trip through OpenCode (reads a file)
opencode run --model llama-swap/qwen3.5-4b-3d-coder \
  "Read /etc/hostname using the read tool"
```

#### Removing auto-registered duplicates

`llama-scan` matches curated fragments by **model ID**, and curated IDs
(`minicpm-v-4.5`) differ from generated ones (`minicpm-v-4_5`), so deleting an
`auto-*.yaml` alone is not enough: the timer recreates it within 2 minutes. The
file must also be ignored:

```text
# /share/Skylab/LLMS/llama-swap.d/.llama-ignore
MiniCPM-V-4_5-Q4_K_M.gguf
PaddleOCR-VL-1.6-GGUF.gguf
Qwen2.5-VL-7B-Instruct-Q4_K_M.gguf
Qwen3VL-4B-Instruct-Q4_K_M.gguf
```

```bash
rm /share/Skylab/LLMS/llama-swap.d/auto-{minicpm-v-4_5,paddleocr-vl-1.6-gguf,qwen2.5-vl-7b-instruct,qwen3vl-4b-instruct}.yaml
llama-swap --validate --config-dir /share/Skylab/LLMS/llama-swap.d
```

**Caveat:** an ignored GGUF is invisible to `llama-scan` forever. If its curated
fragment is later deleted, the model disappears from llama-swap until you remove
the line from `.llama-ignore` (or register it by hand).

---

## Implementation Plan (Step-by-Step)

1. **Step 1 — Update `flake.nix`** *(done)*:
   `nixpkgs-unstable` and `pi` (`github:earendil-works/pi/stable`) are declared as inputs, and `pkgs-unstable` + `inputs` are passed to the modules via `specialArgs`.
2. **Step 2 — Create `modules/programs/agents.nix`** *(done)*:
   Installs `pkgs-unstable.opencode`, `inputs.pi.packages.${pkgs.stdenv.hostPlatform.system}.default`, `gh`, `ripgrep`, `fd`, `fzf`, `jq`, enables `programs.nix-ld`, sets `linger = true` for `mainUser` and relaxes the OpenSSH forwarding limits.
3. **Step 3 — Register the Module** *(done)*:
   `../../modules/programs/agents.nix` is imported in `hosts/SKYLAB/configuration.nix`.
4. **Step 4 — Apply on SKYLAB**:
   Run `update-nix` on SKYLAB (the first build of Pi from source takes a few minutes), then authenticate:
   ```bash
   opencode auth login
   pi    # then /login inside the TUI
   ```
5. **Step 5 — Pair Orca**:
   On each client machine, add `skylab` under **Settings → SSH** in Orca, click **Test**, then create a remote worktree with **Run on → skylab** and launch `OpenCode` or `Pi`.

### Post-deployment verification

```bash
# Binaries must resolve from a non-interactive SSH shell (this is what Orca uses)
ssh zipang@skylab "which opencode pi && opencode --version && pi --version"

# nix-ld shim present (required by Orca's managed server)
ssh zipang@skylab "ls -l /run/current-system/sw/share/nix-ld/lib/ld.so"

# User lingering enabled (sessions survive logout)
ssh zipang@skylab "loginctl show-user zipang --property=Linger"
```

---

## Headless Operations & Troubleshooting

### Verify Installed Versions & Paths
Confirm that non-interactive SSH shells (used by Orca) can resolve both agent binaries and `nix-ld`:

```bash
# Test from a remote LAN machine over non-interactive SSH
ssh zipang@skylab "which opencode pi rg fd gh && opencode --version && pi --version"

# Verify nix-ld dynamic linker shim is active on SKYLAB
ssh zipang@skylab "ls -la /run/current-system/sw/share/nix-ld/lib/ld.so"
```

### OpenCode Service & Daemon Management
```bash
# Check the per-user background OpenCode service status and listening URL
opencode service status

# Verify API health of the background server
opencode api get /api/info

# Restart the per-user background server if stuck
opencode service restart

# Follow OpenCode application logs in real time
tail -f ~/.local/share/opencode/log/opencode.log
```

### Pi Session & Package Management
```bash
# Resume the most recent Pi session in the current folder
pi --continue

# Refresh the cached model catalog from pi.dev
pi update --models

# Inspect Pi configuration and session storage
ls -la ~/.pi/agent/
```
*(Note: Because Pi is installed via Nix, `pi update` will not self-mutate the binary; update Pi declaratively via `nix flake update pi` and `update-nix`.)*

### Build Failure: `opencode` node_modules Hash Mismatch
During `update-nix`, the rebuild may fail with:

```text
error: hash mismatch in fixed-output derivation '...-opencode-node_modules-2.2.5.drv':
         specified: sha256-xfOVcw1+waLVNhFDwzOtzxrUSQEogvn88YomydOlhwc=
            got:    sha256-prx9dX7kUvs/E3zopkaPk5LXh3xJAy5sZeum/W8L7cA=
```

This is an upstream Nixpkgs regression, not a local configuration problem: the `node_modules` hash was computed with bun 1.4.2, then bun 1.4.4 changed the generated tree. See [NixOS/nixpkgs#582673](https://github.com/NixOS/nixpkgs/issues/582673) (fixed by [PR #582675](https://github.com/NixOS/nixpkgs/pull/582675)).

The `pkgs-unstable` overlay in `flake.nix` rewrites the hash **only while the broken one is present**, so it disables itself automatically once `nixos-unstable` advances past the fix. When that happens, delete the overlay.

To confirm the workaround is no longer needed, check the hash nixpkgs ships:

```bash
nix eval --raw nixpkgs-unstable#opencode.version
nix eval --raw nixpkgs-unstable#opencode.node_modules.outputHash
```

If the output no longer equals the `brokenHash` in the overlay, the fix has landed and the overlay can be removed.

### Orca Managed SSH Server Troubleshooting
If Orca on your laptop connects over SSH but remote terminals fail to spawn:
1. Check **Settings → SSH Hosts** and **Settings → Managed servers** in the Orca desktop UI.
2. From your client terminal, inspect or recover the managed server environment on SKYLAB:
   ```bash
   orca environment list --json
   orca environment status --environment skylab --json
   orca environment recover --environment skylab --json
   ```
3. If a prebuilt binary inside `~/.orca` complains about a missing shared library (`.so`), check which library is needed with `ldd` and add the corresponding package to `programs.nix-ld.libraries` in `modules/programs/agents.nix`.
