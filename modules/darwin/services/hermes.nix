# Hermes Agent gateway on macOS: launchd user agent + Caddy reverse proxy.
#
# Runs `hermes gateway run` as a user-level launchd agent, exposing:
#   http://127.0.0.1:<port>/          Webapp + gateway (Tailnet-only via Caddy)
#   http://127.0.0.1:<apiServer.port>/ OpenAI-compatible API server
#
# Caddy routes are added to services.reverse-proxy for Tailnet exposure.
# Auto-detects the local AI backend (LiteLLM hub or inference endpoint).
{
  config,
  inputs,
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
  cfg = config.services.hermes-hub;
  home = "/Users/${config.system.primaryUser}";
  hermesHome = "${home}/.hermes";

  # Work around NousResearch/hermes-agent's nix/pm-packages.nix unconditionally
  # patching patchelf for a 0.19.2 regression.
  hermesPmPackages =
    let
      patchelfSafe =
        if pkgs.stdenv.hostPlatform.isLinux && lib.versionOlder pkgs.patchelf.version "0.19" then
          pkgs.patchelf // { overrideAttrs = _: pkgs.patchelf; }
        else
          pkgs.patchelf;
    in
    lib.filterAttrs (_: lib.isDerivation) (
      pkgs.callPackage "${inputs.hermes-agent}/nix/pm-packages.nix" {
        patchelf = patchelfSafe;
      }
    );

  # Work around NousResearch/hermes-agent's nix/pnpm-deps-hash matching Linux
  # while fetchPnpmDeps on aarch64-darwin produces a different hash, and pass
  # the bundled wheel version so plugin `requires_hermes` gates work.
  hermesPkg =
    inputs.hermes-agent.packages.${pkgs.stdenv.hostPlatform.system}.default.override
      (prev: {
        version = "1.0.6";
        pmPackages = hermesPmPackages;
        callPackage =
          fn: args:
          let
            realFetchPnpmDeps = prev.callPackage ({ fetchPnpmDeps }: fetchPnpmDeps) { };
            wrappedFetchPnpmDeps =
              pnpmArgs:
              realFetchPnpmDeps (
                if
                  (pnpmArgs.pname or "") == "hermes-agent"
                  && (pnpmArgs.hash or "") == "sha256-kY6Z5MxqrLBwlTFSdiA9gZ/HkaIBtPbsV5JJJLXBgAM="
                then
                  pnpmArgs // { hash = "sha256-6J+Tag4XzdXUjmBY8ygQQmidTLYntgLZbpq0AwRJzfI="; }
                else
                  pnpmArgs
              );
          in
          prev.callPackage fn (
            args
            // lib.optionalAttrs (
              pkgs.stdenv.hostPlatform.isDarwin
              && (builtins.isPath fn || builtins.isString fn)
              && baseNameOf (toString fn) == "lib.nix"
            ) { fetchPnpmDeps = wrappedFetchPnpmDeps; }
          );
      });

  whisperSttBaseUrl =
    if cfg.publicUrl != "" then
      "${lib.removeSuffix "/hermes" cfg.publicUrl}/whisper/v1"
    else
      "http://127.0.0.1:9090/v1";

  defaultPublicUrl =
    if config.services.tailscale.enable && config.services.tailscale.tailnetDomain != null then
      "https://${config.networking.hostName}.${config.services.tailscale.tailnetDomain}/hermes"
    else
      "";

  # Auto-detect the local AI backend URL
  llmBaseUrl =
    if config.services.local-ai.enable && config.services.local-ai.hub.enable then
      "http://127.0.0.1:${toString config.services.local-ai.hub.port}/v1"
    else if config.services.local-ai.enable then
      "http://127.0.0.1:${toString config.services.local-ai.port}/v1"
    else
      cfg.llmBaseUrl;

  hubMasterKey =
    if
      config.services.local-ai.enable
      && config.services.local-ai.hub.enable
      && config.services.local-ai.hub.masterKey != null
    then
      config.services.local-ai.hub.masterKey
    else
      "local";

  # Generate config.yaml at launch (launchd can't do ExecStartPre easily)
  configGenScript = pkgs.writeShellScript "hermes-gateway-config-gen" ''
    set -euo pipefail

    mkdir -p ${lib.escapeShellArg cfg.stateDir}
    token_file=${lib.escapeShellArg "${cfg.stateDir}/session-token"}
    if [ ! -s "$token_file" ]; then
      umask 077
      ${pkgs.python3}/bin/python3 -c 'import secrets; print(secrets.token_urlsafe(32))' > "$token_file"
      chmod 0600 "$token_file"
    fi

    hermes_home=${lib.escapeShellArg cfg.hermesHome}
    mkdir -p "$hermes_home"
    cfg_file="$hermes_home/config.yaml"

    ${pkgs.python3.withPackages (p: [ p.pyyaml ])}/bin/python3 - \
      "$cfg_file" \
      ${lib.escapeShellArg (toString cfg.port)} \
      ${lib.escapeShellArg cfg.publicUrl} \
      ${lib.escapeShellArg cfg.llmBaseUrl} \
      ${lib.escapeShellArg cfg.defaultModel} \
      ${lib.escapeShellArg cfg.cronModel} \
      ${lib.escapeShellArg hubMasterKey} \
      ${lib.escapeShellArg (builtins.toJSON cfg.allowedTelegramUsers)} \
      ${lib.escapeShellArg whisperSttBaseUrl} <<'PY'
    import json, os, sys, yaml

    (
        cfg_path, port_str, public_url, llm_base_url,
        default_model, cron_model, hub_api_key,
        allowed_users_json, whisper_base_url,
    ) = sys.argv[1:10]
    allowed_users = json.loads(allowed_users_json)

    data = {}
    if os.path.exists(cfg_path):
        with open(cfg_path, "r", encoding="utf-8") as f:
            loaded = yaml.safe_load(f)
            if isinstance(loaded, dict):
                data = loaded

    webapp = data.get("webapp") or {}
    webapp["enabled"] = True
    webapp["host"] = "127.0.0.1"
    webapp["port"] = int(port_str)
    if public_url:
        webapp["public_url"] = public_url
    data["webapp"] = webapp

    model = data.get("model") or {}
    model["provider"] = "custom"
    model["base_url"] = llm_base_url
    model["default"] = default_model
    if model.get("api_key") in (None, "", "local"):
        model["api_key"] = hub_api_key
    data["model"] = model

    cron = data.get("cron") or {}
    cron["model"] = cron_model
    data["cron"] = cron

    stt = data.get("stt") or {}
    stt.setdefault("enabled", True)
    stt.setdefault("provider", "openai")
    stt_openai = stt.get("openai") or {}
    stt_openai.setdefault("base_url", whisper_base_url)
    stt_openai.setdefault("api_key", "local")
    stt_openai.setdefault("model", "whisper-1")
    stt["openai"] = stt_openai
    stt.setdefault("local", {}).setdefault("model", "base")
    data["stt"] = stt

    plugins_cfg = data.get("plugins") or {}
    enabled = plugins_cfg.get("enabled") or []
    if "hermes-mobile-voice" not in enabled:
        enabled.append("hermes-mobile-voice")
    plugins_cfg["enabled"] = enabled
    data["plugins"] = plugins_cfg

    if allowed_users:
        platforms = data.get("platforms") or {}
        telegram = platforms.get("telegram") or {}
        telegram["allowed_users"] = allowed_users
        platforms["telegram"] = telegram
        data["platforms"] = platforms

    tmp_path = cfg_path + ".tmp"
    with open(tmp_path, "w", encoding="utf-8") as f:
        yaml.safe_dump(data, f, sort_keys=False)
    os.chmod(tmp_path, 0o600)
    os.replace(tmp_path, cfg_path)
    PY
  '';

  # Wrapper script that generates config then runs the gateway
  gatewayWrapper = pkgs.writeShellScript "hermes-gateway-launch" ''
    set -euo pipefail
    ${configGenScript}
    exec ${hermesPkg}/bin/hermes gateway run --replace
  '';
in
{
  options.services.hermes-hub = {
    enable = mkEnableOption "Hermes Agent always-on gateway, Webapp, and API server behind Caddy";

    port = mkOption {
      type = types.port;
      default = 9120;
      description = "Loopback port for the Hermes gateway Webapp listener.";
    };

    apiServer = {
      enable = mkEnableOption "Hermes OpenAI-compatible API server behind Caddy at /hermes-api" // {
        default = true;
      };

      port = mkOption {
        type = types.port;
        default = 8642;
        description = "Loopback port for the Hermes OpenAI-compatible API server.";
      };
    };

    hermesHome = mkOption {
      type = types.str;
      default = hermesHome;
      description = "Hermes home directory (HERMES_HOME).";
    };

    stateDir = mkOption {
      type = types.str;
      default = "${home}/Library/Application Support/hermes";
      description = "State directory for session token.";
    };

    publicUrl = mkOption {
      type = types.str;
      default = defaultPublicUrl;
      description = "External URL where Caddy serves the Hermes Webapp (empty for loopback-only).";
    };

    llmBaseUrl = mkOption {
      type = types.str;
      default = llmBaseUrl;
      description = ''
        OpenAI-compatible LLM endpoint. Auto-detected from the local AI backend:
        uses the LiteLLM hub port if enabled, otherwise the inference endpoint.
      '';
    };

    defaultModel = mkOption {
      type = types.str;
      default = "auto";
      description = "Default interactive model (smart router with sensitivity guardrail).";
    };

    cronModel = mkOption {
      type = types.str;
      default = "local-fast";
      description = "Model used for scheduled cron jobs and heartbeats.";
    };

    allowedTelegramUsers = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Strict Telegram sender allowlist.";
    };
  };

  config = mkIf cfg.enable {
    # Ensure state directory exists
    launchd.user.agents.hermes-gateway-preinit = {
      serviceConfig = {
        ProgramArguments = [
          "${pkgs.coreutils}/bin/mkdir"
          "-p"
          cfg.stateDir
        ];
        RunAtLoad = true;
        KeepAlive.SuccessfulExit = false;
      };
    };

    # Hermes gateway as a user launchd agent
    launchd.user.agents.hermes-gateway = {
      serviceConfig = {
        ProgramArguments = [ "${gatewayWrapper}" ];
        EnvironmentVariables = {
          HERMES_HOME = cfg.hermesHome;
          HERMES_DASHBOARD_SESSION_TOKEN = "file:${cfg.stateDir}/session-token";
        }
        // lib.optionalAttrs cfg.apiServer.enable {
          API_SERVER_ENABLED = "true";
          API_SERVER_HOST = "127.0.0.1";
          API_SERVER_PORT = toString cfg.apiServer.port;
        }
        // lib.optionalAttrs (cfg.allowedTelegramUsers != [ ]) {
          TELEGRAM_ALLOWED_USERS = lib.concatStringsSep "," cfg.allowedTelegramUsers;
        };
        RunAtLoad = true;
        KeepAlive = true;
        ThrottleInterval = 10;
        StandardOutPath = "/tmp/hermes-gateway.log";
        StandardErrorPath = "/tmp/hermes-gateway.log";
      };
    };

    # Caddy reverse-proxy routes for Tailnet exposure
    services.reverse-proxy.extraConfig = ''
      redir /hermes /hermes/
      handle_path /hermes/* {
        reverse_proxy 127.0.0.1:${toString cfg.port} {
          header_up X-Forwarded-Prefix /hermes
        }
      }
    '';

    services.reverse-proxy.routes."/hermes-api" = mkIf cfg.apiServer.enable {
      to = "127.0.0.1:${toString cfg.apiServer.port}";
      strip = true;
    };
  };
}
