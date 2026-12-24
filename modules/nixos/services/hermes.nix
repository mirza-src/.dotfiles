# Always-on Hermes Agent gateway + Webapp + OpenAI-compatible API server
# (runs on any machine with Tailscale as a reachable Hermes endpoint).
#
# Listens on 127.0.0.1:<port> (Webapp/gateway) and optionally
# 127.0.0.1:<apiServer.port> (OpenAI-compatible API server) only; Caddy
# (services.reverse-proxy) exposes them tailnet-only at:
#   https://<host>.<tailnet>/hermes/      (Webapp + Desktop/mobile WebSocket)
#   https://<host>.<tailnet>/hermes-api/  (OpenAI-compatible API server)
#
# The gateway auto-detects the local AI backend:
#   - If local-ai.hub is enabled → uses http://127.0.0.1:<hub.port>/v1
#   - Otherwise → uses http://127.0.0.1:<local-ai.port>/v1
#
# Optional auth credentials (basic auth, Nous OAuth, API_SERVER_KEY) live in
# `environmentFile` (never in the Nix store). When `publicUrl` is set, Hermes
# requires an auth provider even on a loopback bind; preStart generates a
# persistent random session token at `<stateDir>/session-token` so the gateway
# always starts cleanly out of the box.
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
  inherit (pkgs.stdenv.hostPlatform) system;

  # Work around NousResearch/hermes-agent's nix/pm-packages.nix unconditionally
  # patching patchelf for a 0.19.2 regression (NixOS/patchelf#672), which fails
  # to apply when nixpkgs ships patchelf 0.15.2.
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

  hermesPkg = inputs.hermes-agent.packages.${system}.default.override {
    version = "1.0.6";
    pmPackages = hermesPmPackages;
  };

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

  # Auto-detect the local AI backend URL:
  #   - If local-ai.hub is enabled → use the hub's LiteLLM endpoint
  #   - Otherwise → use the local inference endpoint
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

  pythonWithYaml = pkgs.python3.withPackages (p: [ p.pyyaml ]);

  preStartScript = pkgs.writeShellScript "hermes-gateway-prestart" ''
    set -euo pipefail

    token_file=${lib.escapeShellArg "${cfg.stateDir}/session-token"}
    if [ ! -s "$token_file" ]; then
      umask 077
      ${pkgs.python3}/bin/python3 -c 'import secrets; print(secrets.token_urlsafe(32))' > "$token_file"
      chmod 0600 "$token_file"
    fi

    hermes_home=${lib.escapeShellArg cfg.hermesHome}
    mkdir -p "$hermes_home"
    cfg_file="$hermes_home/config.yaml"

    ${pythonWithYaml}/bin/python3 - \
      "$cfg_file" \
      ${lib.escapeShellArg (toString cfg.port)} \
      ${lib.escapeShellArg cfg.publicUrl} \
      ${lib.escapeShellArg (toString llmBaseUrl)} \
      ${lib.escapeShellArg cfg.defaultModel} \
      ${lib.escapeShellArg cfg.cronModel} \
      ${lib.escapeShellArg hubMasterKey} \
      ${lib.escapeShellArg (builtins.toJSON cfg.allowedTelegramUsers)} \
      ${lib.escapeShellArg whisperSttBaseUrl} <<'PY'
    import json
    import os
    import sys
    import yaml

    (
        cfg_path,
        port_str,
        public_url,
        llm_base_url,
        default_model,
        cron_model,
        hub_api_key,
        allowed_users_json,
        whisper_base_url,
    ) = sys.argv[1:10]
    allowed_users = json.loads(allowed_users_json)

    data = {}
    if os.path.exists(cfg_path):
        with open(cfg_path, "r", encoding="utf-8") as f:
            loaded = yaml.safe_load(f)
            if isinstance(loaded, dict):
                data = loaded

    webapp = data.get("webapp")
    if not isinstance(webapp, dict):
        webapp = {}
    webapp["enabled"] = True
    webapp["host"] = "127.0.0.1"
    webapp["port"] = int(port_str)
    if public_url:
        webapp["public_url"] = public_url
    data["webapp"] = webapp

    model = data.get("model")
    if not isinstance(model, dict):
        model = {}
    model["provider"] = "custom"
    model["base_url"] = llm_base_url
    model["default"] = default_model
    if model.get("api_key") in (None, "", "local"):
        model["api_key"] = hub_api_key
    data["model"] = model

    cron = data.get("cron")
    if not isinstance(cron, dict):
        cron = {}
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
    for plugin_name in ("hermes-mobile-voice",):
        if plugin_name not in enabled_plugins:
            enabled_plugins.append(plugin_name)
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

    tmp_path = cfg_path + ".tmp"
    with open(tmp_path, "w", encoding="utf-8") as f:
        yaml.safe_dump(data, f, sort_keys=False)
    os.chmod(tmp_path, 0o600)
    os.replace(tmp_path, cfg_path)
    PY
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

    user = mkOption {
      type = types.str;
      default = config.host.primaryUser;
      description = "User running the Hermes gateway (shares ~/.hermes and ~/.ai-persona).";
    };

    group = mkOption {
      type = types.str;
      default = "users";
    };

    hermesHome = mkOption {
      type = types.str;
      default = "/home/${config.host.primaryUser}/.hermes";
      description = "Hermes home directory (HERMES_HOME).";
    };

    stateDir = mkOption {
      type = types.str;
      default = "/var/lib/hermes";
      description = "State directory for session token and optional secrets.env.";
    };

    environmentFile = mkOption {
      type = types.str;
      default = "/var/lib/hermes/secrets.env";
      description = "Optional runtime env file for dashboard auth and API_SERVER_KEY.";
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
      description = "Model used for scheduled cron jobs and heartbeats (pinned to local GPU).";
    };

    allowedTelegramUsers = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Strict Telegram sender allowlist (written to config.yaml and environment when non-empty).";
    };
  };

  config = mkIf cfg.enable {
    systemd.tmpfiles.rules = [
      "d ${cfg.stateDir} 0750 ${cfg.user} ${cfg.group} -"
    ];

    systemd.services.hermes-gateway = {
      description = "Hermes Agent gateway (Webapp, mobile, and API server)";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];

      # Expose the user's Home Manager binaries (opencode, agy, profile-aware claude)
      # so Hermes can delegate repo tasks via its coding-agent skill.
      path = [
        "/etc/profiles/per-user/${cfg.user}/bin"
        "/home/${cfg.user}/.local/bin"
      ];

      environment = {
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

      serviceConfig = {
        Type = "simple";
        User = cfg.user;
        Group = cfg.group;
        WorkingDirectory = "/home/${cfg.user}";
        EnvironmentFile = [ "-${cfg.environmentFile}" ];
        ExecStartPre = "${preStartScript}";
        ExecStart = "${hermesPkg}/bin/hermes gateway run --replace";
        Restart = "on-failure";
        RestartSec = 5;
      };
    };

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
