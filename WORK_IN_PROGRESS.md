# WORK IN PROGRESS

## 1. Public Domain & SSL (Cloudflare Migration)
We are moving DNS resolution to Cloudflare to enable the ACME DNS-01 challenge (for self-renewing SSL certificates).

### Tasks:
- [x] **Manual: Cloudflare Setup**
    1. **Add Site**: Log in to Cloudflare, click "Add a Site" on the dashboard, and enter your domain name.
    2. **Select Plan**: Choose the "Free" plan at the bottom and click "Continue".
    3. **Review DNS**: Cloudflare will scan existing records. Verify them and click "Continue".
    4. **Change Nameservers**: 
        - Log in to Namecheap.
        - Go to your Domain List > Manage > Nameservers.
        - Change from "Namecheap BasicDNS" to "Custom DNS".
        - Enter the two nameservers provided by Cloudflare (e.g., `ashley.ns.cloudflare.com`).
    5. **Wait for Propagation**: It can take from 10 minutes to 24 hours for the change to be active.
    6. **Create API Token**: 
        - Go to `My Profile > API Tokens > Create Token`.
        - Use "Edit zone DNS" template.
        - Under "Zone Resources", select `Specific zone` and choose your domain.
        - Copy the token immediately (it's only shown once).
- [ ] **Secrets**: Store the Cloudflare API Token in `secrets/secrets.yaml` (managed via sops).
    - Key: `acme/cloudflare_token`
    - Format: `CLOUDFLARE_DNS_API_TOKEN=your_token_here`
- [x] **NixOS**: Implement `modules/system/acme.nix` with the DNS-01 challenge provider.
- [x] **Nginx**: Update `modules/services/nginx.nix` to use the ACME certificate.

## Current State
- Domain points to `<PUBLIC_IP>`.
- Port 80/443 are closed (Router/Firewall).
- ACME DNS-01 is the chosen path for SSL.


---

## 2. Netbird - Self-hosted Zero Trust Mesh VPN

We are self-hosting the entire Netbird stack (Management, Signal, Relay, and Dashboard) to create a private mesh network. This allows secure, P2P access to services like Immich and Jellyfin without exposing them to the public internet.

### Architecture Decisions
- **Orchestration**: `virtualisation.oci-containers` (Docker) managed by NixOS.
- **Identity Provider**: Integrated with **PocketID** via OIDC.
- **Components**:
    - `netbird-management`: The core API and coordination service.
    - `netbird-signal`: Lightweight peer discovery service.
    - `netbird-dashboard`: Web UI for network management.
    - `coturn`: STUN/TURN relay for NAT traversal.
- **Database**: SQLite (built-in to Management for simplicity in homelab).
- **Networking**: Nginx reverse proxy for Dashboard and Management API.

### Implementation Plan

#### Phase 1: Documentation & Planning
- [x] **Create `/docs/netbird.md`**
    - Overview of the P2P mesh and OIDC flow.
    - Guide for client installation (Mobile/PC).
    - Instructions for accessing private services (Immich/Jellyfin).

#### Phase 2: Module Development
- [ ] **Create `/modules/services/netbird-server.nix`**
    - Define OCI containers for all components.
    - Configure OIDC environment variables for PocketID.
    - Setup data persistence in `/var/lib/netbird`.
    - Configure `coturn` for relay functionality.

- [ ] **Update Nginx Configuration**
    - Add virtual host for `netbird.${config.server.publicDomain}`.
    - Configure gRPC proxying for the Management API.

#### Phase 3: PocketID Integration
- [ ] **Configure OIDC Client in PocketID**
    - Name: "Netbird"
    - Redirect URI: `https://netbird.<domain>/auth/callback`
    - Get Client ID and Secret.

#### Phase 4: Testing & Deployment
- [ ] Deploy to SKYLAB.
- [ ] Test `netbird up` from a remote device.
- [ ] Verify P2P connection (via `netbird status`).

### Current State
- ✅ Plan defined in `WORK_IN_PROGRESS.md`.
- ✅ Documentation draft created.

---

## 3. Stable Diffusion - local image generation service

Goal: a LAN-only image generation service (`https://img.<privateDomain>`),
sibling to the llama.cpp service, using `sd-server` from stable-diffusion.cpp on
the Vulkan/RADV stack we already run.

### Design decisions
- **Runtime**: `stable-diffusion-cpp` from `nixpkgs-unstable`
  (`master-1104`, 2026-11-14), overridden with `vulkanSupport = true`. PyTorch
  stacks (ComfyUI/A1111) are excluded: `gfx904` is not ROCm-supported.
- **No proxy**: `sd-server` owns the model context and exposes its own API
  families (OpenAI `/v1`, A1111 `/sdapi/v1`, native `/sdcpp/v1`); llama-swap
  cannot front it.
- **Model library**: one shared volume for every modality — the existing
  `@llms` subvolume at `/share/Skylab/LLMS`, with `text/` for llama.cpp GGUF
  and `images/` for diffusion models (SD-WebUI category folders:
  `checkpoints/`, `vae/`, `text_encoders/`, ...). No extra subvolume.
- **VRAM strategy**: auto-fit with `--max-vram 3.5`; daily driver is SD 1.5
  (fits fully in 4 GiB). SDXL works with RAM spill but is slow.
- **Ports**: `127.0.0.1:9932` (llama-swap keeps 9931).

### Deliverables
- [x] `docs/stable-diffusion.md` (service documentation standard)
- [x] `modules/services/stable-diffusion.nix` (systemd unit, users, tmpfiles,
      nginx vhost, Vulkan package override)
- [x] `scripts/sd-download` (fetch into a category folder + catalog refresh)
- [x] `modules/system/storage.nix`: shared `LLMS/text` + `LLMS/images` layout (no new subvolume)
- [x] `hosts/SKYLAB/configuration.nix`: import the module
- [x] `README.md`: link to the new page
- [ ] Review by the user (no commit yet)

### Pending manual steps on SKYLAB
1. Run the migration helper (moves `*.gguf` into `text/`, backs up the
   fragments, rewrites the auto ones, moves stale Nix-seeded fragments aside
   and re-seeds them):

   ```bash
   migrate-llms.sh --fix
   ```

   `--dry-run` shows the plan, `--yes` skips the confirmation.

2. Deploy: `update-nix` (recreates the curated fragment with the `text/` path
   and seeds `LLMS/images/`).

3. Verify the binary names and the Vulkan build:

   ```bash
   ls -l /run/current-system/sw/bin/sd-*
   systemctl status stable-diffusion.service
   journalctl -u stable-diffusion.service | grep -i -E 'vulkan|backend|device'
   ```

4. Download the SD 1.5 checkpoint and load it:

   ```bash
   sd-download Comfy-Org/stable-diffusion-v1-5-archive \
     v1-5-pruned-emaonly-fp16.safetensors
   curl -s http://127.0.0.1:9932/sdcpp/v1/model-files | jq
   ```

5. Smoke test a 512x512 generation (see `docs/stable-diffusion.md#generating-an-image-openai-compatible-api`),
   then measure timings. If SD 1.5 is comfortable, evaluate an SD-Turbo or
   SDXL-Turbo checkpoint and record the numbers in the docs.

### Open questions
- Confirm that the nixpkgs build installs `sd-server` (the package `meta`
  declares `mainProgram = "sd"`, while the CMake install targets are `sd-cli`
  and `sd-server`). If only `sd` exists, update `sdServer` in the module.
- Decide whether the Web UI matters; the nixpkgs build has no pnpm frontend, so
  it is API-only unless we package the frontend or serve a prebuilt one with
  `--serve-html-path`.
- If image generation becomes a daily habit, consider preloading the SD 1.5
  checkpoint at startup (`startupModel` in the module) instead of loading it
  through the API after each restart.
