# macOS half of services.local-ai (../common/services/local-ai.nix):
# runs llama-server (Metal) or mlx_lm.server (Apple MLX)
# as launchd user agents on 127.0.0.1 behind Tailnet-only Caddy reverse proxies.
# Logs: /tmp/{llama-models,local-ai-server}.log.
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
    };

    launchd.user.agents.llama-models = mkIf (cfg.engine == "llama-cpp" || cfg.stt.enable) {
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
      ProgramArguments =
        if cfg.engine == "mlx" then
          mlxServerArgs
        else
          [ "${cfg.mkWaitForModel "local-ai-server" modelPath llamaServerArgs}" ];
      RunAtLoad = true;
      KeepAlive = true;
      ThrottleInterval = 30;
      StandardOutPath = "/tmp/local-ai-server.log";
      StandardErrorPath = "/tmp/local-ai-server.log";
    };

    launchd.user.agents.whisper-server = mkIf cfg.stt.enable {
      serviceConfig = {
        ProgramArguments = [
          "${cfg.mkWaitForModel "whisper-server" cfg.stt.modelPath [
            "${pkgs.whisper-cpp}/bin/whisper-server"
            "--host"
            "127.0.0.1"
            "--port"
            (toString cfg.stt.backendPort)
            "--model"
            cfg.stt.modelPath
            "--inference-path"
            "/v1/audio/transcriptions"
            "--convert"
          ]}"
        ];
        RunAtLoad = true;
        KeepAlive = true;
        ThrottleInterval = 30;
        StandardOutPath = "/tmp/whisper-server.log";
        StandardErrorPath = "/tmp/whisper-server.log";
      };
    };

    launchd.user.agents.local-ai-router = mkIf cfg.router.enable {
      serviceConfig = {
        ProgramArguments = [ "${cfg.router.command}" ];
        RunAtLoad = true;
        KeepAlive = true;
        ThrottleInterval = 5;
        StandardOutPath = "/tmp/local-ai-router.log";
        StandardErrorPath = "/tmp/local-ai-router.log";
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
