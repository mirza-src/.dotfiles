# 3-node Tailnet hybrid AI architecture (NixOS and macOS). Platform halves in
# ../nixos/services/local-ai.nix and ../darwin/services/local-ai.nix run the
# inference engine (llama-server or mlx_lm.server) and optional whisper-server
# on localhost behind Caddy (services.reverse-proxy).
#
#   http://<host>:<port>/v1            This node's inference backend (Tailnet-only)
#   https://<host>.<tailnet>/whisper/  Local Whisper STT server (via Caddy)
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    mkEnableOption
    mkIf
    mkOption
    types
    ;
  cfg = config.services.local-ai;
  inherit (pkgs.stdenv.hostPlatform) isDarwin;

  internal = config.services.reverse-proxy.privateRanges;

  defaultModels = {
    coder = {
      repo = "HauhauCS/Qwen3.6-35B-A3B-Uncensored-HauhauCS-Aggressive";
      file = if isDarwin then "Qwen3.6-35B-A3B-Uncensored-HauhauCS-Aggressive-IQ4_XS.gguf" else "Qwen3.6-35B-A3B-Uncensored-HauhauCS-Aggressive-Q4_K_P.gguf";
      mlxModel = null;
      extraArgs = [
        "--temp"
        "0.6"
        "--top-p"
        "0.95"
        "--top-k"
        "20"
        "--min-p"
        "0"
      ]
      ++ lib.optionals (!isDarwin && (cfg.gpuAcceleration or null) == "cuda") [
        "-ot"
        ".ffn_.*_exps.=CPU"
      ];
    };
    reason = {
      repo = "llmfan46/gemma-4-31B-it-uncensored-heretic-v1-GGUF";
      file = "gemma-4-31B-it-uncensored-heretic-Q4_K_M.gguf";
      mlxModel = "mlx-community/gemma-4-31B-it-uncensored-heretic-4bit";
      extraArgs = [ ];
    };
    fast = {
      repo = "HauhauCS/Qwen3.5-9B-Uncensored-HauhauCS-Aggressive";
      file = "Qwen3.5-9B-Uncensored-HauhauCS-Aggressive-Q4_K_M.gguf";
      mlxModel = null;
      extraArgs = [ ];
    };
  };

  pullCommand = pkgs.writeShellScript "llama-models-pull" ''
    export HF_HOME=${lib.escapeShellArg "${cfg.modelDir}/.hf"} HF_HUB_DISABLE_TELEMETRY=1
    status=0
    pull() {
      local repo=$1 dir=$2 file=$3
      ${lib.getExe pkgs.huggingface-cli} download "$repo" "$file" --local-dir "$dir" || status=1
    }
    ${lib.optionalString (cfg.engine == "llama-cpp") ''
      pull ${lib.escapeShellArg cfg.model.repo} ${lib.escapeShellArg "${cfg.modelDir}/${cfg.model.repo}"} ${lib.escapeShellArg cfg.model.file}
    ''}
    ${lib.optionalString
      (cfg.stt.enable && cfg.stt.modelPath == "${cfg.modelDir}/${cfg.stt.modelFile}")
      ''
        pull "ggerganov/whisper.cpp" ${lib.escapeShellArg cfg.modelDir} ${lib.escapeShellArg cfg.stt.modelFile}
      ''
    }
    exit $status
  '';

  # Per-role defaults sized to fill each node's VRAM / unified memory with system headroom:
  # - fast (zephyrus, RTX 5070 Ti 12GB, Qwen3.5-9B ~6GB): 128k / 2 = 64k/slot
  # - coder/balanced (legion, RTX 4080 16GB, Qwen3.6-35B MoE CPU-offloaded ~8.7GB): 256k / 2 = 128k/slot
  # - reason/deep (macbook-pro, M1 Pro 32GB, Gemma 4 31B ~18.3GB): 128k / 1 = 128k/slot
  roleDefaults = {
    fast = {
      contextSize = 131072;
      parallel = 2;
    };
    coder = {
      contextSize = 262144;
      parallel = 2;
    };
    reason = {
      contextSize = 131072;
      parallel = 1;
    };
  };

  # Rewrite the current host's node URL to its loopback backendPort so local
  # requests don't hairpin through Tailscale/Caddy and work even offline.
  resolvedRouterNodes = map (
    node:
    if node.name == config.networking.hostName then
      node // { url = "http://127.0.0.1:${toString cfg.backendPort}/v1"; }
    else
      node
  ) cfg.router.nodes;

  resolvedSttNodes = map (
    node:
    if cfg.stt.enable && node.name == config.networking.hostName then
      node // { url = "http://127.0.0.1:${toString cfg.stt.backendPort}/v1"; }
    else
      node
  ) cfg.router.sttNodes;

  routerCommand = pkgs.writeShellScript "local-ai-router" ''
    exec ${pkgs.python3}/bin/python3 ${./local-ai-router.py} \
      --host 127.0.0.1 \
      --port ${lib.escapeShellArg (toString cfg.router.port)} \
      --nodes-json ${lib.escapeShellArg (builtins.toJSON resolvedRouterNodes)} \
      --stt-nodes-json ${lib.escapeShellArg (builtins.toJSON resolvedSttNodes)}
  '';

  mkTailnetProxy = port: backendPort: ''
    :${toString port} {
      @outside not remote_ip ${internal}
      handle @outside {
        abort
      }
      reverse_proxy 127.0.0.1:${toString backendPort} {
        flush_interval -1
      }
    }
  '';
in
{
  options.services.local-ai = {
    enable = mkEnableOption "local Tailnet AI node (llama-server / MLX and optional Whisper STT)";

    role = mkOption {
      type = types.enum [
        "coder"
        "reason"
        "fast"
      ];
      description = "Role of this host in the 3-node Tailnet AI cluster.";
    };

    engine = mkOption {
      type = types.enum [
        "llama-cpp"
        "mlx"
      ];
      default = "llama-cpp";
      description = "Inference backend used on this host.";
    };

    port = mkOption {
      type = types.port;
      default =
        {
          coder = 8081;
          reason = 8082;
          fast = 8083;
        }
        .${cfg.role};
      description = "Tailnet-only Caddy port exposing this node's OpenAI-compatible API.";
    };

    backendPort = mkOption {
      type = types.port;
      default = cfg.port + 1000;
      description = "Loopback port the local inference server listens on.";
    };

    llamaCpp = mkOption {
      type = types.package;
      default = pkgs.llama-cpp;
      defaultText = lib.literalExpression "pkgs.llama-cpp";
      description = "llama.cpp package providing llama-server.";
    };

    modelDir = mkOption {
      type = types.str;
      description = "Directory where GGUF model files are stored (set per platform).";
    };

    model = {
      alias = mkOption {
        type = types.str;
        default =
          {
            coder = "qwen3.6-35b-a3b";
            reason = "gemma-4-31b";
            fast = "qwen3.5-9b";
          }
          .${cfg.role};
        description = "Model alias served by the local inference server.";
      };
      repo = mkOption {
        type = types.str;
        default = defaultModels.${cfg.role}.repo;
        description = "Hugging Face repository for the GGUF model.";
      };
      file = mkOption {
        type = types.str;
        default = defaultModels.${cfg.role}.file;
        description = "GGUF filename inside model.repo.";
      };
      mlxModel = mkOption {
        type = types.nullOr types.str;
        default = defaultModels.${cfg.role}.mlxModel;
        description = "Hugging Face MLX model ID when engine = \"mlx\".";
      };
      contextSize = mkOption {
        type = types.ints.positive;
        default = roleDefaults.${cfg.role}.contextSize;
        description = "Context window size in tokens.";
      };
      parallel = mkOption {
        type = types.ints.positive;
        default = roleDefaults.${cfg.role}.parallel;
        description = "Maximum concurrent decoding slots for llama-server (ctx-size is split evenly across slots).";
      };
      extraArgs = mkOption {
        type = types.listOf types.str;
        default = defaultModels.${cfg.role}.extraArgs;
        description = "Extra command-line arguments passed to llama-server.";
      };
    };

    stt = {
      enable = mkEnableOption "local Whisper speech-to-text server (whisper.cpp, exposed via Caddy at /whisper)";
      backendPort = mkOption {
        type = types.port;
        default = 9090;
        description = "Loopback port whisper-server listens on.";
      };
      modelFile = mkOption {
        type = types.str;
        default = "ggml-large-v3-turbo.bin";
        description = "GGML Whisper model filename downloaded from ggerganov/whisper.cpp.";
      };
      modelPath = mkOption {
        type = types.str;
        default = "${cfg.modelDir}/${cfg.stt.modelFile}";
        description = "Path to the GGML Whisper model file.";
      };
    };

    router = {
      enable = mkEnableOption "local loopback OpenAI-compatible router aggregating all Tailnet nodes" // {
        default = true;
      };
      port = mkOption {
        type = types.port;
        default = 8080;
        description = "Loopback port the aggregating router listens on (http://127.0.0.1:<port>/v1).";
      };
      nodes = mkOption {
        type = types.listOf (
          types.submodule {
            options = {
              name = mkOption {
                type = types.str;
                description = "Host name of the Tailnet AI node (matched against networking.hostName for loopback optimization).";
              };
              url = mkOption {
                type = types.str;
                description = "OpenAI-compatible base URL (with /v1) for this node.";
              };
            };
          }
        );
        default = [
          {
            name = "legion";
            url = "http://legion:8081/v1";
          }
          {
            name = "zephyrus";
            url = "http://zephyrus:8083/v1";
          }
          {
            name = "macbook-pro";
            url = "http://macbook-pro:8082/v1";
          }
        ];
        description = "Upstream Tailnet AI nodes aggregated by the loopback router.";
      };
      sttNodes = mkOption {
        type = types.listOf (
          types.submodule {
            options = {
              name = mkOption {
                type = types.str;
                description = "Host name of the STT node (matched against networking.hostName for loopback optimization).";
              };
              url = mkOption {
                type = types.str;
                description = "OpenAI-compatible Whisper base URL (with /v1) for this node.";
              };
            };
          }
        );
        default = [
          {
            name = "legion";
            url = "https://legion.tailc4d4bc.ts.net/whisper/v1";
          }
          {
            name = "macbook-pro";
            url = "https://macbook-pro.tailc4d4bc.ts.net/whisper/v1";
          }
          {
            name = "zephyrus";
            url = "https://zephyrus.tailc4d4bc.ts.net/whisper/v1";
          }
        ];
        description = "Priority-ordered Whisper STT nodes (best/fastest first) with automatic failover.";
      };
      command = mkOption {
        type = types.package;
        readOnly = true;
        internal = true;
        default = routerCommand;
        description = "Executes local-ai-router bound to 127.0.0.1.";
      };
    };

    pullCommand = mkOption {
      type = types.package;
      readOnly = true;
      internal = true;
      default = pullCommand;
      description = "Downloads the configured GGUF model (and Whisper model if enabled) into modelDir.";
    };

    mkWaitForModel = mkOption {
      type = types.anything;
      readOnly = true;
      internal = true;
      default =
        name: path: args:
        pkgs.writeShellScript "${name}-start" ''
          while [ ! -s ${lib.escapeShellArg path} ]; do
            sleep 10
          done
          exec ${lib.escapeShellArgs args}
        '';
      description = "Wraps a server command so it waits for its model file before execing.";
    };
  };

  config = mkIf cfg.enable {
    environment.systemPackages = lib.optional (cfg.engine == "llama-cpp") cfg.llamaCpp;

    services.reverse-proxy = {
      enable = true;
      extraSites = mkTailnetProxy cfg.port cfg.backendPort;
      routes."/whisper" = mkIf cfg.stt.enable {
        to = "127.0.0.1:${toString cfg.stt.backendPort}";
        strip = true;
      };
    };
  };
}
