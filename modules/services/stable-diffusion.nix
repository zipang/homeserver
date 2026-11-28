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
