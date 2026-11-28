# stable-diffusion.cpp (image generation)

## Overview

[`stable-diffusion.cpp`](https://github.com/leejet/stable-diffusion.cpp) is a
self-contained C/C++ inference engine for **diffusion image models**. On SKYLAB
it runs as `sd-server`, a single process that exposes a small Web UI (when
built with the frontend) plus three HTTP API families: OpenAI-compatible
(`/v1/...`), AUTOMATIC1111-compatible (`/sdapi/v1/...`) and native
(`/sdcpp/v1/...`).

```
client ──https──> nginx ──> sd-server 127.0.0.1:9932  (Vulkan/RADV)
                                │
                                ├── chat-style: POST /v1/images/generations
                                └── one model context loaded at a time
```

- **sd-server** listens on `127.0.0.1:9932`; Nginx exposes it at
  `https://img.<privateDomain>`.
- **One model context at a time** (4 GiB of VRAM on the Vega M GH). A new load
  unloads the previous model; loading is rejected while a generation or a
  queued job is pending (`HTTP 409 model_busy`).
- Models live in `/share/Skylab/LLMS/images` (the shared model volume on
  MEDIAS, next to `/share/Skylab/LLMS/text` for GGUF), organised in SD-WebUI
  style **category folders** that sd-server scans.
- Unlike llama.cpp, **there is no proxy layer**: llama-swap cannot front
  sd-server because the model-loading semantics and the API are different.

Configured in **`modules/services/stable-diffusion.nix`**. The package
(`stable-diffusion-cpp`) comes from `nixpkgs-unstable` (build `master-1104`,
2026-11-14) and is **overridden with `vulkanSupport = true`**: the default
nixpkgs build is CPU-only.

### Why stable-diffusion.cpp and not PyTorch?

Same reason as llama.cpp: the RX Vega M GH is `gfx904`, which ROCm does not
support, so ComfyUI / A1111 / `diffusers` (all CUDA/ROCm-first) would fall back
to CPU or fail outright. `stable-diffusion.cpp` ships a Vulkan backend that runs
on the Mesa RADV driver we already install for llama.cpp.

### Why not llama.cpp?

llama.cpp is a **language-model** runtime: it accepts images as input through a
`mmproj` projector but it cannot produce pixels (it has no VAE, no sampler
loop). A GGUF of a diffusion model is only the UNet/DiT; generating an image
needs the transformer **plus** a text encoder **plus** a VAE, driven by a
sampler. See
[Models evaluated and rejected](./llama-cpp.md#models-evaluated-and-rejected)
for the candidate that triggered this analysis (MiniMax-H3-Image).

### Model fit at a glance (4 GiB VRAM)

| Model family | Weights (fp16 / quantized) | Peak VRAM | Verdict on SKYLAB |
| --- | --- | --- | --- |
| **SD 1.5** (default target) | ~2.0 GB | ~2.5 GiB @ 512×512 | ✅ fits entirely |
| SD 1.5 @ 768×768 | ~2.0 GB | ~3.5–4 GiB | ⚠️ auto-fit spills to RAM |
| SD 2.1 | ~2.5 GB | ~3 GiB @ 512×512 | ✅ fits |
| SDXL base / SDXL-Turbo | ~6.9 GB | ~8–10 GiB @ 1024×1024 | ⚠️ RAM spill, slow |
| FLUX.1 / FLUX.2 / MiniMax-H3 | 8–23 GB + big encoders | ≫ 4 GiB | ❌ out of scope |

The service therefore targets **SD 1.5** as its daily driver and documents SDXL
as an "it works but be patient" option.

Related pages: [llama.cpp](./llama-cpp.md), [Nginx](./nginx.md),
[ZFS Storage](./zfs-storage.md), [Monitoring](./monitoring.md).

## Configuration Reference

* Upstream: <https://github.com/leejet/stable-diffusion.cpp>
* Server manual: [`examples/server/README.md`](https://github.com/leejet/stable-diffusion.cpp/blob/master/examples/server/README.md)
* Server API: [`examples/server/api.md`](https://github.com/leejet/stable-diffusion.cpp/blob/master/examples/server/api.md)
* SD 1.x / 2.x / SDXL guide: [`docs/models/sd.md`](https://github.com/leejet/stable-diffusion.cpp/blob/master/docs/models/sd.md)
* Performance knobs: [`docs/guides/performance.md`](https://github.com/leejet/stable-diffusion.cpp/blob/master/docs/guides/performance.md)
* Package: [`stable-diffusion-cpp` (unstable)](https://search.nixos.org/packages?channel=unstable&query=stable-diffusion-cpp)
* Graphics stack: [`hardware.graphics.enable`](https://search.nixos.org/options?channel=25.11&query=hardware.graphics.enable)
* HF CLI: [`python3Packages.huggingface-hub`](https://search.nixos.org/packages?channel=25.11&query=huggingface-hub)

## Full Configuration Template

```nix
{ config, pkgs, pkgs-unstable, lib, ... }:

let
  # Image models live in the shared model volume on MEDIAS (btrfs subvolume
  # @llms, see modules/system/storage.nix), in their own subdirectory:
  #
  #   /share/Skylab/LLMS/text/    llama.cpp GGUF models
  #   /share/Skylab/LLMS/images/  diffusion models (this module)
  #
  # NFS publishes the volume as /share/Skylab/LLMS, so models can be copied
  # from any machine on the LAN and survive a NixOS reinstall.
  #
  # sd-server scans SD-WebUI style *category* folders below this root; the
  # directory name decides the role of the file, never its extension:
  #   checkpoints/        single-file SD 1.x / SD 2.x / SDXL checkpoints
  #   diffusion_models/   bare UNet/DiT weights (Flux, ...)
  #   text_encoders/      CLIP-L, T5, Qwen3-VL ...
  #   tokenizers/         tokenizer JSON when the encoder ships separately
  #   vae/                standalone VAE
  #   loras/              LoRA / LyCORIS
  #   recipes/            optional user recipes (*.json)
  modelsDir = "/share/Skylab/LLMS/images";

  # Loopback only; nginx publishes it as https://img.<privateDomain>.
  # llama-swap owns 9931, so pick the next port.
  port = 9932;

  # Vulkan build. The RX Vega M GH is a Vega 12 part (gfx904) that ROCm does
  # not support, while Mesa RADV does - same reasoning as llama.cpp (see
  # docs/llama-cpp.md). `stable-diffusion-cpp` defaults to a CPU-only build.
  sdPkg = pkgs-unstable.stable-diffusion-cpp.override { vulkanSupport = true; };
  sdServer = "${sdPkg}/bin/sd-server";

  # Model loaded when the service starts (absolute path inside modelsDir).
  # Empty = start with no model: the service is up and answers, generation
  # endpoints return HTTP 503 until one is loaded through the API. This keeps
  # the unit bootable even when the weights are not downloaded yet.
  startupModel = "";

  # Per-device VRAM budget in GiB for auto-fit (weights + compute buffers).
  # The card has 4 GiB: keep ~0.5 GiB for the Vulkan driver and desktop-less
  # scanout buffers. Auto-fit spills to RAM when the budget is exceeded.
  maxVram = "3.5";

  execArgs = [
    sdServer
    "--model-dir ${modelsDir}"
    "--listen-ip 127.0.0.1"
    "--listen-port ${toString port}"
    "--max-vram ${maxVram}"
    "--log-level info"
  ]
  ++ lib.optional (startupModel != "") "-m ${startupModel}";
in
{
  # sd-server is a single process that owns the model context (one model at a
  # time). Unlike llama.cpp there is no separate proxy: sd-server exposes its
  # own OpenAI-compatible, A1111-compatible and native APIs, so llama-swap
  # cannot front it.
  systemd.services.stable-diffusion = {
    description = "stable-diffusion.cpp - local image generation (sd-server)";
    after = [ "network.target" ];
    wantedBy = [ "multi-user.target" ];
    unitConfig.RequiresMountsFor = [ modelsDir ];

    serviceConfig = {
      Type = "simple";
      User = "stable-diffusion";
      Group = "stable-diffusion";
      SupplementaryGroups = [ "video" "render" "users" ];
      StateDirectory = "stable-diffusion";
      StateDirectoryMode = "0750";
      WorkingDirectory = "/var/lib/stable-diffusion";
      ExecStart = lib.concatStringsSep " " execArgs;
      Restart = "on-failure";
      RestartSec = 10;

      # Hardening: the model library is read-only here, only the state
      # directory is writable.
      NoNewPrivileges = true;
      PrivateTmp = true;
      PrivateDevices = false; # the Vulkan backend needs /dev/dri
      ProtectHome = true;
      ProtectSystem = "strict";
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
      RestrictNamespaces = true;
      RestrictRealtime = true;
      LockPersonality = true;
      ReadOnlyPaths = [ modelsDir ];
    };
  };

  users.groups.stable-diffusion = { };
  users.users.stable-diffusion = {
    isSystemUser = true;
    group = "stable-diffusion";
    extraGroups = [ "video" "render" "users" ];
    home = "/var/lib/stable-diffusion";
  };

  # Category folders are created on the server: sd-server only scans existing
  # directories, and `sd-download` refuses to write into a missing one.
  systemd.tmpfiles.rules = [
    "d ${modelsDir} 2775 zipang users -"
    "d ${modelsDir}/checkpoints 2775 zipang users -"
    "d ${modelsDir}/diffusion_models 2775 zipang users -"
    "d ${modelsDir}/text_encoders 2775 zipang users -"
    "d ${modelsDir}/tokenizers 2775 zipang users -"
    "d ${modelsDir}/vae 2775 zipang users -"
    "d ${modelsDir}/loras 2775 zipang users -"
    "d ${modelsDir}/recipes 2775 zipang users -"
    "d ${modelsDir}/.cache/huggingface 2775 zipang users -"
  ];

  # Mesa/RADV driver and Vulkan ICDs under /run/opengl-driver. Already enabled
  # by modules/services/llama-cpp.nix, repeated here so this service can be
  # deployed on its own without a hidden dependency.
  hardware.graphics = {
    enable = true;
    enable32Bit = false;
    extraPackages = [ pkgs.vulkan-loader ];
  };

  # --- Reverse proxy -------------------------------------------------------
  services.nginx.virtualHosts."img.${config.server.privateDomain}" = {
    onlySSL = true;
    sslCertificate = "/var/lib/secrets/certs/skylab.crt";
    sslCertificateKey = "/var/lib/secrets/certs/skylab.key";

    # No application-level authentication: keep it on the LAN.
    extraConfig = ''
      allow 192.168.1.0/24;
      allow 127.0.0.1;
      allow ::1;
      deny all;
    '';

    # Image generation is a single long request (no token streaming): raise the
    # timeouts well above the default. Body size covers img2img/edit uploads.
    locations."/" = {
      proxyPass = "http://127.0.0.1:${toString port}";
      proxyWebsockets = true;
      extraConfig = ''
        proxy_buffering off;
        proxy_cache off;
        proxy_read_timeout 900s;
        proxy_send_timeout 900s;
        client_max_body_size 64m;
      '';
    };
  };

  environment.systemPackages = [
    sdPkg                           # provides sd-server / sd-cli
    pkgs.vulkan-loader
    pkgs.python3Packages.huggingface-hub # `hf download`, used by sd-download
  ];
}
```

## Operational Guides

### Where models live

Models are stored in **`/share/Skylab/LLMS/images/`**, the image subtree of the
shared model volume on the **MEDIAS** drive (`@llms` btrfs subvolume, shared
with llama.cpp, mounted by `modules/system/storage.nix`):

```nix
fileSystems."/share/Skylab/LLMS" = {
  device = "/dev/disk/by-label/MEDIAS";
  fsType = "btrfs";
  options = [ "subvol=@llms" "compress=zstd" "noatime" ];
};
```

Because `/share/Skylab` is exported over NFS with `crossmnt`, the whole volume
is published to the LAN as `/share/Skylab/LLMS`, images included. The tree is
`2775 zipang:users` (setgid) and `stable-diffusion` is a member of `users`.

```
/share/Skylab/LLMS/
├── text/                   llama.cpp GGUF models (other module)
├── images/                 sd-server model root (this module)
│   ├── checkpoints/        SD 1.x / 2.x / SDXL single files
│   ├── diffusion_models/   bare UNet/DiT weights
│   ├── text_encoders/      CLIP-L, T5, Qwen3-VL ...
│   ├── tokenizers/
│   ├── vae/
│   ├── loras/
│   └── recipes/            user recipes (*.json)
└── llama-swap.d/           llama-swap configuration (other module)
```

There is **no extra subvolume to create**: the folders are declared in
`modules/services/stable-diffusion.nix` and created by `tmpfiles` on the first
activation, once the `@llms` subvolume is mounted.

### Downloading models (`sd-download`)

```bash
sd-download <repo> <file> [<file>...] [--to <category>] [--revision <rev>] [--force]
```

Example: the SD 1.5 checkpoint used as the default target.

```bash
# 2.13 GB fp16 (the fp32 variant is 4.27 GB and wastes VRAM on a 4 GiB card)
sd-download Comfy-Org/stable-diffusion-v1-5-archive \
  v1-5-pruned-emaonly-fp16.safetensors

sd-download madebyollin/sdxl-vae-fp16-fix sdxl_vae.safetensors --to vae
```

It downloads into `SD_MODELS_DIR/<category>/` (default
`/share/Skylab/LLMS/images/checkpoints`), fixes ownership, then asks the running
server to rescan its catalog
(`POST /sdcpp/v1/models/refresh`). Run it as `zipang`; it fails with a clear
error if the target category is not writable.

Both this script and `llama-download` go through a hidden `.staging/`
directory: `hf --local-dir` creates metadata in `<local-dir>/.cache/huggingface`
and a temporary sibling file, which fails directly under the root-owned
`/share/Skylab`.

### Loading and switching models

sd-server has no config file: models are selected at runtime through the
catalog API. Discovery first, then load.

```bash
# Recipes (built-in templates: sd1-checkpoint, sdxl-checkpoint, sd-turbo, ...)
curl -s http://127.0.0.1:9932/sdcpp/v1/recipes | jq -r '.recipes[].id'

# Files the server found in each category folder
curl -s http://127.0.0.1:9932/sdcpp/v1/model-files | jq -r '.files[] | "\(.category)\t\(.id)"'

# Load SD 1.5 (the file ID from the previous command)
curl -s -X POST http://127.0.0.1:9932/sdcpp/v1/models/load \
  -H 'Content-Type: application/json' \
  -d '{"recipe":"sd1-checkpoint","models":{"model":"checkpoints/v1-5-pruned-emaonly.safetensors"}}'

# State: empty | loading | ready | error
curl -s http://127.0.0.1:9932/sdcpp/v1/models/status | jq
```

The load request **blocks until the model is ready** (tens of seconds for a
2 GB checkpoint). Use `/sdcpp/v1/models/status` from another shell to watch
`load_elapsed_seconds`. Loading a different selection implicitly unloads the
current model; `/sdcpp/v1/models/unload` releases it explicitly.

File IDs must come from `/sdcpp/v1/model-files` — do not construct them.
Categories come from the **directory**, never from the file extension:
`checkpoints/foo.safetensors` works, `foo.safetensors` at the root does not.

### Generating an image (OpenAI-compatible API)

```bash
curl -s -X POST http://127.0.0.1:9932/v1/images/generations \
  -H 'Content-Type: application/json' \
  -d '{
    "prompt": "a lovely cat, soft studio light, 35mm",
    "size": "512x512",
    "n": 1,
    "output_format": "png"
  }' | jq -r '.data[0].b64_json' | base64 -d > cat.png
```

The response carries the image as base64 in `data[].b64_json`, so `output_format`
is `png`, `jpeg` or `webp`. Sampling settings (steps, CFG, sampler, seed) are
server-side defaults, taken from the recipe or from the extra CLI flags in
`execArgs`; pass them per request with the native API.

Through the LAN vhost, replace `http://127.0.0.1:9932` with
`https://img.<privateDomain>` and add
`--cacert /var/lib/secrets/certs/skylab-ca.crt`.

#### Native async API (progress, cancellation)

```bash
JOB=$(curl -s -X POST http://127.0.0.1:9932/sdcpp/v1/img_gen \
  -H 'Content-Type: application/json' \
  -d '{
        "prompt": "a lovely cat",
        "width": 512,
        "height": 512,
        "seed": 42,
        "sample_params": { "sample_method": "euler_a", "sample_steps": 20 }
      }' | jq -r '.id')
curl -s http://127.0.0.1:9932/sdcpp/v1/jobs/$JOB | jq
curl -s -X POST http://127.0.0.1:9932/sdcpp/v1/jobs/$JOB/cancel
```

Sampling controls (`sample_method`, `sample_steps`, CFG, seed) live under
`sample_params` in the native API; the OpenAI endpoints only accept `prompt`,
`size`, `n` and the output format.

The A1111-shaped `POST /sdapi/v1/txt2img`, `POST /sdapi/v1/img2img` and
`GET /sdapi/v1/progress` endpoints exist for clients that speak that dialect.

### Image-to-image and editing

```bash
curl -s -X POST http://127.0.0.1:9932/v1/images/edits \
  -F 'prompt=the same scene at night, neon lights' \
  -F 'image=@photo.png' \
  -F 'size=512x512' \
  -F 'output_format=png' | jq -r '.data[0].b64_json' | base64 -d > night.png
```

With no `size`, the first uploaded image establishes the generation dimensions.

### SDXL on a 4 GiB card

SDXL at 1024×1024 does not fit in 4 GiB of VRAM. Auto-fit (`--auto-fit on`,
the default) will place the excess weights in RAM and stream them, which works
but is slow (expect minutes per image on this CPU/GPU pair). Prefer
**SDXL-Turbo** (1–4 steps, same memory) or stay at 512×512 with SD 1.5.

### VRAM knobs

| Flag | Effect |
| --- | --- |
| `--max-vram <GiB>` | Auto-fit budget per device; weights beyond it go to RAM. Already set to `3.5` in the module. |
| `--offload-to-cpu` | Keep the weights in RAM and page them into VRAM on demand (slower, but leaves the card almost empty). |
| `--vae-tiling` | Tile VAE encode/decode — helps with large images and low VRAM, can cost a little quality. |
| `--backend diffusion=vulkan0,vae=cpu` | Per-module device assignment (also `te=`, `clip=`, `vae=`). |
| `--params-backend diffusion=disk` | Keep a module's weights on disk (slowest, last resort). |
| `--flash-attn on` | Cuts diffusion memory a few hundred MB. |

These are startup options: add them to `execArgs` in
`modules/services/stable-diffusion.nix`, then redeploy. (Do not use
`systemctl edit`: the unit comes from the Nix module.)

### Web UI

The Nix package is built **without** the pnpm frontend (CMake only enables it
when `pnpm` is available, and it is not in the build inputs), so `GET /` answers
with the plain text `Stable Diffusion Server is running` instead of an editor.
The HTTP APIs are the interface. You can serve your own page with
`--serve-html-path <file>` (add it to `execArgs`), and any external UI that
speaks the A1111 dialect can point at `https://img.<privateDomain>`.

### Start / stop / restart

```bash
sudo systemctl start stable-diffusion.service
sudo systemctl stop stable-diffusion.service
sudo systemctl restart stable-diffusion.service
sudo systemctl status stable-diffusion.service
journalctl -u stable-diffusion.service -f
```

### Endpoints summary

With `server.privateDomain = "skylab.local"`, everything is on the LAN at
`https://img.skylab.local`:

| URL | Purpose |
| --- | --- |
| `POST /v1/images/generations` | OpenAI-style text-to-image |
| `POST /v1/images/edits` | OpenAI-style image editing (multipart) |
| `GET /v1/models` | reports the fixed ID `sd-cpp-local` when ready |
| `POST /sdapi/v1/txt2img`, `/sdapi/v1/img2img` | A1111-compatible generation |
| `GET /sdapi/v1/progress` | A1111-style progress |
| `GET /sdcpp/v1/model-files`, `/recipes`, `/models/status` | catalog and state |
| `POST /sdcpp/v1/models/load`, `/unload`, `/refresh` | model management |
| `POST /sdcpp/v1/img_gen`, `GET /sdcpp/v1/jobs/{id}` | native async jobs |
| `POST /sdcpp/v1/upscale` | standalone upscaling |

There is no API key: the LAN allowlist on the Nginx vhost is the boundary.

## Headless Operations & Troubleshooting

### Logs and status

```bash
journalctl -u stable-diffusion.service -f
journalctl -u stable-diffusion.service -b --no-pager | tail -100
curl -s http://127.0.0.1:9932/sdcpp/v1/models/status | jq
```

`sd-server` logs the chosen backend, the detected devices, the parameter
placement decided by auto-fit and the compute buffer sizes at `info` level; use
`--log-level verbose` for the full decision trace.

### Ports and process checks

```bash
ss -ltnp | grep 9932
systemctl show -p ExecStart,User,Group,StateDirectory stable-diffusion.service
ls -l /run/current-system/sw/bin/sd-*    # expect sd-cli and sd-server
```

### HTTP 503 `model_not_loaded`

No model is loaded. This is the normal state after a restart when
`startupModel = ""`. Load one:

```bash
curl -s -X POST http://127.0.0.1:9932/sdcpp/v1/models/load \
  -H 'Content-Type: application/json' \
  -d '{"recipe":"sd1-checkpoint","models":{"model":"checkpoints/<file>"}}'
```

`HTTP 409 model_busy` means a generation or queued job is still running;
`HTTP 422 model_load_failed` means the selection was valid but the weights could
not be loaded (corrupt file, wrong recipe, out of memory).

### A downloaded file does not show up in the catalog

```bash
ls -l /share/Skylab/LLMS/images/checkpoints
curl -s -X POST http://127.0.0.1:9932/sdcpp/v1/models/refresh | jq
curl -s http://127.0.0.1:9932/sdcpp/v1/model-files | jq -r '.errors[]?'
findmnt /share/Skylab/LLMS
```

Usual causes: the file is in the wrong category folder, the `.gguf`/`.safetensors`
download is still incomplete, or the service cannot read the file
(`sudo -u stable-diffusion test -r <file>`).

### Generation is very slow or the service gets OOM-killed

Check the parameter placement in the log: if auto-fit reports weights in RAM,
the model is too large for 4 GiB. Reduce the resolution, switch to a
1–4 step distilled model (SD-Turbo / SDXL-Turbo), add `--vae-tiling`, or lower
`--max-vram` so the driver keeps headroom. `dmesg | tail` shows an OOM kill.

### Vulkan errors

```bash
readlink -f /run/opengl-driver/lib/libvulkan.so.1
vulkaninfo --summary | grep -iE 'deviceName|driverName'
journalctl -u stable-diffusion.service | grep -i -E 'vulkan|backend|device'
```

If `vulkaninfo` sees `AMD RADV VEGA12` but sd-server reports no device, check
that the service runs as `stable-diffusion` with the `render` group and was
restarted after the change.

### Generation times out behind Nginx

Image generation is one long request. The vhost sets
`proxy_read_timeout 900s`; raise it for very large models or resolutions. A 502
with `upstream timed out` means the request took longer than that.

### Unit refuses to start: `RequiresMountsFor` dependency failed

`stable-diffusion.service` is ordered after `share-Skylab-LLMS.mount` (shared
with llama.cpp). If MEDIAS or the `@llms` subvolume is missing, neither service
starts. Check `systemctl status share-Skylab-LLMS.mount` and
`dmesg | grep MEDIAS`.
