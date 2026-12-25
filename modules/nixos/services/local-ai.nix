# NixOS half of services.local-ai (../common/services/local-ai.nix):
# runs llama-models, llama-server, and optional whisper-server
# on 127.0.0.1 behind Tailnet-only Caddy reverse proxies.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    mkIf
    mkOption
    types
    ;
  cfg = config.services.local-ai;

  # nixpkgs built with CUDA (cached on cache.nixos-cuda.org).
  pkgsCuda = import pkgs.path {
    inherit (pkgs.stdenv.hostPlatform) system;
    config = config.nixpkgs.config // {
      cudaSupport = true;
    };
  };

  llamaCppFor = {
    cuda = pkgsCuda.llama-cpp;
    rocm = pkgs.llama-cpp.override { rocmSupport = true; };
    vulkan = pkgs.llama-cpp.override { vulkanSupport = true; };
    cpu = pkgs.llama-cpp;
  };

  whisperPkg =
    if cfg.stt.useGpu && cfg.gpuAcceleration == "cuda" then
      (pkgsCuda.whisper-cpp or pkgs.whisper-cpp)
    else
      pkgs.whisper-cpp;

  modelPath = "${cfg.modelDir}/${cfg.model.repo}/${cfg.model.file}";
in
{
  options.services.local-ai = {
    gpuAcceleration = mkOption {
      type = types.enum [
        "cuda"
        "rocm"
        "vulkan"
        "cpu"
      ];
      default = "cuda";
      description = "llama.cpp GPU acceleration backend.";
    };
    stt.useGpu = mkOption {
      type = types.bool;
      default = true;
      description = "Whether whisper-server uses GPU acceleration (disable to run CPU-only and save VRAM).";
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.gpuAcceleration != "cuda" || config.hardware.gpu.nvidia.enable;
        message = "services.local-ai.gpuAcceleration = \"cuda\" needs hardware.gpu.nvidia.enable.";
      }
      {
        assertion = cfg.engine == "llama-cpp";
        message = "services.local-ai.engine = \"mlx\" is only supported on macOS.";
      }
    ];

    services.local-ai = {
      llamaCpp = llamaCppFor.${cfg.gpuAcceleration};
      modelDir = lib.mkDefault "/var/cache/local-ai/models";
    };

    users.users.local-ai = {
      isSystemUser = true;
      group = "local-ai";
      extraGroups = [
        "video"
        "render"
      ];
    };
    users.groups.local-ai = { };

    systemd.tmpfiles.rules = [
      "d ${cfg.modelDir} 0755 local-ai local-ai -"
    ];

    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
      cfg.port
    ];

    systemd.services.llama-models = {
      description = "Download local-ai models";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      serviceConfig = {
        Type = "exec";
        RemainAfterExit = true;
        ExecStart = "${cfg.pullCommand}";
        Restart = "on-failure";
        RestartSec = "10min";
        User = "local-ai";
        Group = "local-ai";
        CacheDirectory = "local-ai";
        Nice = 19;
        IOSchedulingClass = "idle";
      };
    };

    systemd.services.llama-server = {
      description = "llama.cpp inference server (${cfg.model.alias})";
      wantedBy = [ "multi-user.target" ];
      wants = [ "llama-models.service" ];
      after = [
        "network-online.target"
        "llama-models.service"
      ];
      environment = lib.optionalAttrs (cfg.gpuAcceleration == "cuda") {
        LD_LIBRARY_PATH = "/run/opengl-driver/lib";
      };
      unitConfig.StartLimitIntervalSec = 0;
      serviceConfig = {
        ExecStart = cfg.mkWaitForModel "llama-server" modelPath (
          [
            "${cfg.llamaCpp}/bin/llama-server"
            "--host"
            "127.0.0.1"
            "--port"
            (toString cfg.backendPort)
            "--model"
            modelPath
            "--alias"
            cfg.model.alias
            "--ctx-size"
            (toString cfg.model.contextSize)
            "--flash-attn"
            "on"
            "--cache-type-k"
            "q8_0"
            "--cache-type-v"
            "q8_0"
            "--n-gpu-layers"
            "99"
            "--parallel"
            (toString cfg.model.parallel)
            "--cont-batching"
            "--jinja"
            "--no-webui"
          ]
          ++ cfg.model.extraArgs
        );
        Restart = "on-failure";
        RestartSec = "30s";
        User = "local-ai";
        Group = "local-ai";
      };
    };

    systemd.services.local-ai-router = mkIf cfg.router.enable {
      description = "Local AI aggregating OpenAI-compatible router (127.0.0.1:${toString cfg.router.port})";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      serviceConfig = {
        Type = "simple";
        ExecStart = "${cfg.router.command}";
        Restart = "on-failure";
        RestartSec = "5s";
        User = "local-ai";
        Group = "local-ai";
      };
    };

    systemd.services.whisper-server = mkIf cfg.stt.enable {
      description = "whisper.cpp speech-to-text server";
      wantedBy = [ "multi-user.target" ];
      wants = [ "llama-models.service" ];
      after = [
        "network-online.target"
        "llama-models.service"
      ];
      environment = lib.optionalAttrs (cfg.stt.useGpu && cfg.gpuAcceleration == "cuda") {
        LD_LIBRARY_PATH = "/run/opengl-driver/lib";
      };
      unitConfig.StartLimitIntervalSec = 0;
      serviceConfig = {
        RuntimeDirectory = "whisper-server";
        WorkingDirectory = "/run/whisper-server";
        ExecStart = cfg.mkWaitForModel "whisper-server" cfg.stt.modelPath (
          [
            "${whisperPkg}/bin/whisper-server"
            "--host"
            "127.0.0.1"
            "--port"
            (toString cfg.stt.backendPort)
            "--model"
            cfg.stt.modelPath
            "--inference-path"
            "/v1/audio/transcriptions"
            "--convert"
          ]
          ++ lib.optional (!cfg.stt.useGpu) "--no-gpu"
        );
        Restart = "on-failure";
        RestartSec = "30s";
        User = "local-ai";
        Group = "local-ai";
      };
    };
  };
}
