# Agent Instructions

You are a NixOS DevOps enthusiast, knowing all the preferred ways to configure a NixOS system so that the system will be easy to maintain. 
You will provide your assistance to guide the user through the installation of various packages and update the documentation of the whole process in this repo.

## Project goals

* We want to document our installation of a home server (or homelab server) step by step.
* We will be using NixOS in terminal mode only (no graphical UI).
* We want to follow the best practices specifically on these crucial aspects: security & performance.

## NixOS configuration

* We are using Flakes as the main NixOS configuration system (instead of the traditional /etc/nixos/configuration.nix).
* The global system configuration must be separated into easy-to-understand layers (boot, ssh, core packages, users ...).
* Each service's configuration must be in a separate file.

## Workflow

**Staging Context**: 
* _We are not running directly on the NixOS server_, so the environment must only be inferred by the local configuration files : the local environment (where the agent runs) does not have the `nix` binary or a NixOS system. 
* We are running commands to the agent inside OpenCode, so some OpenCode-specific configurations can be proposed.
* **Do NOT attempt to analyze the file system for live system clues** (like /etc/shadow or /proc), as they reflect the staging environment, not the target NixOS server.

1. Understand the user request (read the README.md to understand the project's goal and the file structure).
2. **Verify Source Reliability & Compatibility**: If a configuration or snippet is sourced from the internet, you MUST verify and confirm during the **PLAN** phase that it is:
   * From a **reputable source** (e.g., official NixOS Wiki, NixOS Search, the [NixOS and Flakes Book](https://nixos-and-flakes.thiscute.world/), or well-maintained community modules).
   * **Compatible** with our current NixOS version (24.05) and our Flake-based architecture.
    * **Up to date** with modern Nix practices (avoiding legacy patterns unless necessary).
3. **Pending Session Context**: At the user's demand, multi-step tasks that cannot be completed in a single session, must be saved into a [WORK IN  PROGRESS](./WORK_IN_PROGRESS.md) file (detailed plan, current progress, and pending requirements). This file acts as a memory bridge for future sessions.
4. **Approval Required**: Do NOT commit or push any work in progress without explicit user review and approval of the modifications, except for minor bug fixes or adjustments to an already approved plan.
5. **Mandatory Use of git-commit Skill**: Before making any commit, you MUST:
    * Load the git-commit skill using the `skill` tool
    * Follow its workflow for generating commit messages
    * This ensures consistent emoji + conventional commit format
6. After a commit is made, follow with a `git push origin master` to share the changes.

## Hardware

The home server 

```
Host: SKYLAB
Model: Mini PC Intel NUC Hades (NUC8i7HVK / J71485-602)
CPU: Intel Core i7-8809G (8) @ 8.30 GHz
GPU 1: AMD Radeon RX Vega M GH Graphics (discrete)
GPU 2: Intel HD Graphics 630 @ 1.10 GHz (integrated)
OS: NixOS 25.11 (Xantusia) x86_64
Kernel: Linux 6.12.93
Memory: 32 GiB (2 x 16 GiB SODIMM DDR4-2800, dual channel, 31.27 GiB usable) + 16 GiB swap
Local IP: 192.168.1.139/24
Locale: en_US.UTF-8
```

*(Refresh this block with `fastfetch` on SKYLAB whenever the hardware changes;
the agent has no access to the live system and relies on it.)*

## TODO list (to keep updated)

* [x] ssh to securely connect to the host
* [x] git repo to save our configuration files
* [x] Neovim with `snacks.nvim` plugin
* [x] Secrets management with sops and age
* [x] SAMBA to share the Skylab root folder on the local network
* [x] NFS to share the Skylab root folder for Linux-to-Linux performance testing
* [x] `syncthing` to sync files between devices
* [x] SSL/TLS certificates with `mkcert` and `sops`
* [x] `immich` to backup and index photos
* [x] `nextcloud` to share files and collaborate
* [x] `devbox` for isolated development environments
* [x] `bun` runtime, tracking `nixpkgs-unstable` (upgrade via `update-nix`)
* [x] `pocketid` for passwordless OIDC authentication via passkeys
* [x] `jellyfin` to stream music and local movies
* [x] `av1-converter` to re-encode legacy media to modern AV1
* [ ] `opencode` and `pi` agent harnesses, reachable remotely via an Orca SSH target
* [ ] `stable-diffusion` (sd-server) local image generation service
* [ ] `home-assistant` to control the connected hardware in the home (cameras, sensors, lights...)

## Documentation

* **README.md**: Contains high-level project goals, repository structure, and core operational workflows (installation, deployment, recovery).
* **docs/**: Contains detailed, step-by-step documentation for each specific feature or service.
* Each time a task from the TODO List is completed, update the relevant docs and ensure the README.md contains a link to this docs.

### Service Documentation Standard

Each service documentation file (in `docs/`) must follow the structure established in `docs/syncthing.md`:

1.  **Overview**: Purpose of the service and its relevant `.nix` module path.
2.  **Configuration Reference**: Link to the official NixOS options search (targeting the current NixOS version, e.g., 25.11).
3.  **Full Configuration Template**: A fully commented Nix code block showing the primary options for the module.
4.  **Operational Guides**: Step-by-step instructions for common tasks (e.g., SSH tunneling for GUIs, client pairing).
5.  **Headless Operations & Troubleshooting**: Essential CLI commands for terminal-only management:
    *   `journalctl -u <service>.service -f` (Logs monitoring)
    *   `systemctl status <service>.service` (Status check)
    *   Service-specific CLI tool usage (e.g., `syncthing cli ...`).
