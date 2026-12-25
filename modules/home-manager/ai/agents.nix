# Cross-platform client setup for Hermes Agent on every host
# (legion, zephyrus, macbook-pro).
#
# - Each host runs its own Hermes gateway (services.hermes-hub) pointing at its
#   local AI backend. The client connects to the local gateway API server
#   (http://127.0.0.1:8642/v1) for model inference and whisper STT.
# - The gateway's config.yaml is seeded only when missing so `hermes model`
#   and manual switching continue to work freely.
# - Persona docs, memory, and skills live directly in ~/.hermes/ (synced via
#   services.home-sync). Use Hermes's built-in antigravity-cli / claude-code
#   skills for delegating coding tasks.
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
  cfg = config.programs.ai-agents;
  secretsExample = pkgs.writeText "local-ai-secrets.env.example" ''
    # Sync from Bitwarden (`bw`) with `ai-secrets-sync` (NEVER commit real keys):
    #   1. Create a Bitwarden Secure Note or Login item named `ai-agents-secrets`
    #      (override with `--item <name>`).
    #   2. Add the keys below as custom fields (name = KEY, value = secret) or as
    #      `KEY=VALUE` lines in the item's Notes (later entries win on duplicates).
    #   3. Run `ai-secrets-sync --restart` (uses $BW_SESSION if set, otherwise
    #      prompts via `bw unlock --raw`).
    #
    # Destinations written with 0600 permissions:
    #   Hermes (legion):   /var/lib/hermes/secrets.env

    # ── Cloud Provider API Keys ─────────────────────────────────────────────
    GEMINI_API_KEY=
    OPENROUTER_API_KEY=

    # ── Hermes Agent & Messaging Channels (legion) ──────────────────────────
    TELEGRAM_BOT_TOKEN=
    TELEGRAM_ALLOWED_USERS=
    # Optional: preStart generates /var/lib/hermes/session-token if unset.
    # For username/password login, prefer `hermes webapp password`.
    HERMES_DASHBOARD_SESSION_TOKEN=
    HERMES_DASHBOARD_BASIC_AUTH_USERNAME=
    HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=
    HERMES_DASHBOARD_BASIC_AUTH_SECRET=
    API_SERVER_KEY=
  '';
in
{
  imports = [
    inputs.hermes-agent.homeManagerModules.default
    inputs.agy-openai.homeManagerModules.default
  ];

  options.programs.ai-agents = {
    enable = mkEnableOption "Hermes Agent client tooling across all hosts";

    desktop.enable = mkEnableOption "Hermes Desktop app" // {
      default = true;
    };

    hermesWebappUrl = mkOption {
      type = types.str;
      default = "https://legion.tailc4d4bc.ts.net/hermes";
      description = "Tailnet URL of the always-on Hermes Agent Webapp.";
    };
  };

  config = mkIf cfg.enable {
    programs.hermes-agent = {
      enable = true;
      package = pkgs.hermes-agent;
      desktop = {
        enable = cfg.desktop.enable;
        package = pkgs.hermes-agent.hermesDesktop;
      };
    };

    home.packages = [ pkgs.ai-secrets-sync ];

    services.agy-openai = {
      enable = true;
      listen = "127.0.0.1:8089";
      mode = "auto";
    };

    home.sessionVariables.HERMES_WEBAPP_URL = cfg.hermesWebappUrl;

    home.file =
      let
        profilesDir = ../../../users/mirza/.hermes/profiles;
        profileDirs =
          if builtins.pathExists profilesDir then
            lib.filterAttrs (_: type: type == "directory") (builtins.readDir profilesDir)
          else
            { };
        profileFiles = lib.concatMapAttrs (
          profile: _:
          lib.concatMapAttrs (
            file: type:
            lib.optionalAttrs
              (
                type == "regular"
                && builtins.elem file [
                  "config.yaml"
                  "profile.yaml"
                  "SOUL.md"
                ]
              )
              {
                ".hermes/profiles/${profile}/${file}".source =
                  config.lib.dotfiles.mkMutableSymlink (profilesDir + "/${profile}/${file}");
              }
          ) (builtins.readDir (profilesDir + "/${profile}"))
        ) profileDirs;
      in
      profileFiles
      // {
        ".hermes/config.yaml".source =
          config.lib.dotfiles.mkMutableSymlink ../../../users/mirza/.hermes/config.yaml;
        ".hermes/SOUL.md".source =
          config.lib.dotfiles.mkMutableSymlink ../../../users/mirza/.hermes/SOUL.md;
        ".hermes/USER.md".source =
          config.lib.dotfiles.mkMutableSymlink ../../../users/mirza/.hermes/USER.md;
        ".hermes/VOICE_GUIDE.md".source =
          config.lib.dotfiles.mkMutableSymlink ../../../users/mirza/.hermes/VOICE_GUIDE.md;
        ".hermes/MEMORY.md".source =
          config.lib.dotfiles.mkMutableSymlink ../../../users/mirza/.hermes/MEMORY.md;
        ".hermes/skills/email-calendar-digest/SKILL.md".source =
          config.lib.dotfiles.mkMutableSymlink ../../../users/mirza/.hermes/skills/email-calendar-digest/SKILL.md;
        ".hermes/skills/job-search/SKILL.md".source =
          config.lib.dotfiles.mkMutableSymlink ../../../users/mirza/.hermes/skills/job-search/SKILL.md;
        ".hermes/skills/trip-planning/SKILL.md".source =
          config.lib.dotfiles.mkMutableSymlink ../../../users/mirza/.hermes/skills/trip-planning/SKILL.md;
        ".hermes/skills/antigravity-cli".source =
          "${inputs.hermes-agent}/optional-skills/autonomous-ai-agents/antigravity-cli";
      };

    xdg.configFile."local-ai/secrets.env.example".source = secretsExample;
  };
}
