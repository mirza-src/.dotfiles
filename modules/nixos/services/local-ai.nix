# NixOS half of services.local-ai (../common/services/local-ai.nix):
# runs llama-models, llama-server, and optional LiteLLM hub and whisper-server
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
    if cfg.gpuAcceleration == "cuda" then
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
      hub.environmentFile = lib.mkDefault "/var/lib/litellm/secrets.env";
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
    ]
    ++ lib.optional cfg.hub.enable cfg.hub.port;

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
        ExecStartPre = "${pkgs.coreutils}/bin/test -s ${lib.escapeShellArg modelPath}";
        ExecStart = lib.escapeShellArgs (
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

    systemd.services.litellm = mkIf cfg.hub.enable {
      description = "LiteLLM unified Tailnet AI hub";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      environment = {
        PYTHONPATH = builtins.dirOf (toString cfg.hub.autoRouterFile);
        LITELLM_NON_ROOT = "true";
        LITELLM_UI_PATH = "/var/lib/litellm-proxy/ui";
        CUSTOM_TIKTOKEN_CACHE_DIR = "/var/cache/litellm/tiktoken";
      };
      serviceConfig = {
        ExecStart = lib.escapeShellArgs [
          (lib.getExe pkgs.litellm)
          "--host"
          "127.0.0.1"
          "--port"
          (toString cfg.hub.backendPort)
          "--config"
          (toString cfg.hub.configFile)
        ];
        Restart = "on-failure";
        RestartSec = "5s";
        DynamicUser = true;
        StateDirectory = "litellm-proxy";
        CacheDirectory = "litellm";
        EnvironmentFile = mkIf (cfg.hub.environmentFile != null) [
          "-${cfg.hub.environmentFile}"
        ];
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
      environment = lib.optionalAttrs (cfg.gpuAcceleration == "cuda") {
        LD_LIBRARY_PATH = "/run/opengl-driver/lib";
      };
      unitConfig.StartLimitIntervalSec = 0;
      serviceConfig = {
        RuntimeDirectory = "whisper-server";
        WorkingDirectory = "/run/whisper-server";
        ExecStartPre = "${pkgs.coreutils}/bin/test -s ${lib.escapeShellArg cfg.stt.modelPath}";
        ExecStart = lib.escapeShellArgs [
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
        ];
        Restart = "on-failure";
        RestartSec = "30s";
        User = "local-ai";
        Group = "local-ai";
      };
    };
  };
}
