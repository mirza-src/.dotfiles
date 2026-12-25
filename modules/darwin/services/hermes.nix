# Hermes Agent gateway on macOS: launchd user agent + Caddy reverse proxy.
#
# Runs `hermes gateway run` as a user-level launchd agent, exposing:
#   http://127.0.0.1:<port>/          Webapp + gateway (Tailnet-only via Caddy)
#   http://127.0.0.1:<apiServer.port>/ OpenAI-compatible API server
#
# Caddy routes are added to services.reverse-proxy for Tailnet exposure.
# Model routing and providers are configured in `~/.hermes/config.yaml`
# (defaulting to `smart_router` when `model.provider` is unset).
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
  cfg = config.services.hermes-hub;
  home = "/Users/${config.system.primaryUser}";
  hermesHome = "${home}/.hermes";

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
      ${lib.escapeShellArg cfg.defaultModel} \
      ${lib.escapeShellArg cfg.cronModel} \
      ${lib.escapeShellArg (builtins.toJSON cfg.allowedTelegramUsers)} \
      ${lib.escapeShellArg whisperSttBaseUrl} <<'PY'
    import copy
    import json
    import os
    import sys
    import tempfile
    import yaml

    (
        cfg_path,
        port_str,
        public_url,
        default_model,
        cron_model,
        allowed_users_json,
        whisper_base_url,
    ) = sys.argv[1:8]
    allowed_users = json.loads(allowed_users_json)

    cfg_exists = os.path.exists(cfg_path)
    data = {}
    if cfg_exists:
        with open(cfg_path, "r", encoding="utf-8") as f:
            loaded = yaml.safe_load(f)
            if isinstance(loaded, dict):
                data = loaded
    original_data = copy.deepcopy(data)

    webapp = data.get("webapp")
    if not isinstance(webapp, dict):
        webapp = {}
    webapp["enabled"] = True
    webapp["host"] = "127.0.0.1"
    webapp["port"] = int(port_str)
    if public_url and not webapp.get("public_url"):
        webapp["public_url"] = public_url
    data["webapp"] = webapp

    model = data.get("model")
    if not isinstance(model, dict):
        model = {}
    model.setdefault("provider", "smart_router")
    model.setdefault("default", default_model)
    if model.get("provider") == "smart_router":
        model.pop("base_url", None)
        model.pop("api_key", None)
    data["model"] = model

    cron = data.get("cron")
    if not isinstance(cron, dict):
        cron = {}
    if cron.get("model") in (None, ""):
        cron["model"] = cron_model
    data["cron"] = cron

    stt = data.get("stt")
    if not isinstance(stt, dict):
        stt = {}
    stt.setdefault("enabled", True)
    stt.setdefault("provider", "openai")
    stt_openai = stt.get("openai")
    if not isinstance(stt_openai, dict):
        stt_openai = {}
    stt_openai.setdefault("base_url", whisper_base_url)
    stt_openai.setdefault("api_key", "local")
    stt_openai.setdefault("model", "whisper-1")
    stt["openai"] = stt_openai
    stt_local = stt.get("local")
    if not isinstance(stt_local, dict):
        stt_local = {}
    stt_local.setdefault("model", "base")
    stt["local"] = stt_local
    data["stt"] = stt

    plugins_cfg = data.get("plugins")
    if not isinstance(plugins_cfg, dict):
        plugins_cfg = {}
    enabled_plugins = plugins_cfg.get("enabled")
    if not isinstance(enabled_plugins, list):
        enabled_plugins = []
    for plugin_name in ("hermes-mobile-voice", "smart_router_ui"):
        if plugin_name not in enabled_plugins:
            enabled_plugins.append(plugin_name)
    if "agy-delegate" in enabled_plugins:
        enabled_plugins.remove("agy-delegate")
    plugins_cfg["enabled"] = enabled_plugins
    data["plugins"] = plugins_cfg

    if allowed_users:
        platforms = data.get("platforms")
        if not isinstance(platforms, dict):
            platforms = {}
        telegram = platforms.get("telegram")
        if not isinstance(telegram, dict):
            telegram = {}
        telegram["allowed_users"] = allowed_users
        platforms["telegram"] = telegram
        data["platforms"] = platforms

    if not cfg_exists or data != original_data:
        target_path = os.path.realpath(cfg_path)
        with tempfile.NamedTemporaryFile(
            dir=os.path.dirname(target_path),
            delete=False,
            mode="w",
            encoding="utf-8",
        ) as f:
            tmp_path = f.name
            yaml.safe_dump(data, f, sort_keys=False)
        os.chmod(tmp_path, 0o600)
        os.replace(tmp_path, target_path)
    PY
  '';

  # Wrapper script that generates config then runs the gateway
  gatewayWrapper = pkgs.writeShellScript "hermes-gateway-launch" ''
    set -euo pipefail
    ${configGenScript}
    exec ${pkgs.hermes-agent}/bin/hermes gateway run --replace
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

    defaultModel = mkOption {
      type = types.str;
      default = "auto";
      description = "Default interactive model (smart router with sensitivity guardrail).";
    };

    cronModel = mkOption {
      type = types.str;
      default = "qwen3.5-9b";
      description = "Default model used for scheduled cron jobs when unset in config.yaml.";
    };

    allowedTelegramUsers = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Strict Telegram sender allowlist.";
    };
  };

  config = mkIf cfg.enable {
    # Hermes gateway as a user launchd agent
    launchd.user.agents.hermes-gateway = {
      serviceConfig = {
        ProgramArguments = [ "${gatewayWrapper}" ];
        EnvironmentVariables = {
          HERMES_HOME = cfg.hermesHome;
          HERMES_DASHBOARD_SESSION_TOKEN = "file:${cfg.stateDir}/session-token";
        }
        // lib.optionalAttrs (cfg.publicUrl != "") {
          HERMES_WEBAPP_URL = cfg.publicUrl;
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
        StandardOutPath = "${home}/Library/Logs/hermes-gateway.log";
        StandardErrorPath = "${home}/Library/Logs/hermes-gateway.log";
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
