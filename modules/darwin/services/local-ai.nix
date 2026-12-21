# macOS half of services.local-ai (../common/services/local-ai.nix):
# runs llama-server (Metal) or mlx_lm.server (Apple MLX) and optional LiteLLM
# as launchd user agents on 127.0.0.1 behind Tailnet-only Caddy reverse proxies.
# Logs: /tmp/{llama-models,local-ai-server,litellm}.log.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkIf mkOption types;
  cfg = config.services.local-ai;
  home = "/Users/${config.system.primaryUser}";
  modelPath = "${cfg.modelDir}/${cfg.model.repo}/${cfg.model.file}";

  llamaServerArgs = [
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
    "--parallel"
    (toString cfg.model.parallel)
    "--cont-batching"
    "--jinja"
    "--no-webui"
  ]
  ++ cfg.model.extraArgs;

  mlxCommand =
    if pkgs.python3Packages ? mlx-lm then
      [ "${pkgs.python3.withPackages (p: [ p.mlx-lm ])}/bin/mlx_lm.server" ]
    else
      [
        "/usr/bin/env"
        "PATH=${home}/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        "mlx_lm.server"
      ];

  mlxServerArgs = mlxCommand ++ [
    "--model"
    cfg.model.mlxModel
    "--host"
    "127.0.0.1"
    "--port"
    (toString cfg.backendPort)
    "--max-tokens"
    "8192"
  ];
in
{
  options.services.local-ai.gpuMemoryMB = mkOption {
    type = types.nullOr types.ints.positive;
    # 32 GB Mac: macOS lets the GPU wire only ~2/3 (21 GB) by default, too
    # little for a 18-20 GB model plus its context. 6 GB stays for the OS.
    default = 26624;
    description = "GPU wired memory limit (sysctl iogpu.wired_limit_mb); null keeps macOS's default.";
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.engine != "mlx" || cfg.model.mlxModel != null;
        message = "services.local-ai.model.mlxModel must be set when engine = \"mlx\".";
      }
    ];

    services.local-ai = {
      modelDir = lib.mkDefault "${home}/Library/Caches/local-ai/models";
      hub.environmentFile = lib.mkDefault "${home}/Library/Application Support/litellm/secrets.env";
    };

    launchd.user.agents.llama-models = mkIf (cfg.engine == "llama-cpp") {
      serviceConfig = {
        ProgramArguments = [ "${cfg.pullCommand}" ];
        RunAtLoad = true;
        KeepAlive.SuccessfulExit = false;
        ThrottleInterval = 600;
        ProcessType = "Background";
        LowPriorityIO = true;
        StandardOutPath = "/tmp/llama-models.log";
        StandardErrorPath = "/tmp/llama-models.log";
      };
    };

    launchd.user.agents.local-ai-server.serviceConfig = {
      ProgramArguments = if cfg.engine == "mlx" then mlxServerArgs else llamaServerArgs;
      RunAtLoad = true;
      KeepAlive = true;
      ThrottleInterval = 30;
      StandardOutPath = "/tmp/local-ai-server.log";
      StandardErrorPath = "/tmp/local-ai-server.log";
    };

    launchd.user.agents.litellm = mkIf cfg.hub.enable {
      serviceConfig = {
        ProgramArguments = [
          "/bin/sh"
          "-c"
          ''
            mkdir -p "$LITELLM_UI_PATH" "$CUSTOM_TIKTOKEN_CACHE_DIR"
            ${lib.optionalString (cfg.hub.environmentFile != null) ''
              if [ -f ${lib.escapeShellArg cfg.hub.environmentFile} ]; then
                set -a
                . ${lib.escapeShellArg cfg.hub.environmentFile}
                set +a
              fi
            ''}
            exec ${lib.getExe pkgs.litellm} --host 127.0.0.1 --port ${toString cfg.hub.backendPort} \
              --config ${toString cfg.hub.configFile}
          ''
        ];
        EnvironmentVariables = {
          PYTHONPATH = builtins.dirOf (toString cfg.hub.autoRouterFile);
          LITELLM_NON_ROOT = "true";
          LITELLM_UI_PATH = "${home}/Library/Application Support/litellm/ui";
          CUSTOM_TIKTOKEN_CACHE_DIR = "${home}/Library/Caches/litellm/tiktoken";
        };
        RunAtLoad = true;
        KeepAlive = true;
        StandardOutPath = "/tmp/litellm.log";
        StandardErrorPath = "/tmp/litellm.log";
      };
    };

    launchd.daemons.iogpu-wired-limit = mkIf (cfg.gpuMemoryMB != null) {
      serviceConfig = {
        ProgramArguments = [
          "/usr/sbin/sysctl"
          "iogpu.wired_limit_mb=${toString cfg.gpuMemoryMB}"
        ];
        RunAtLoad = true;
      };
    };
  };
}
