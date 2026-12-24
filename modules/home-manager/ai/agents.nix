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
  inherit (pkgs.stdenv.hostPlatform) system;
  home = config.home.homeDirectory;
  hermesDir = "${home}/.hermes";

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

  # Work around NousResearch/hermes-agent's nix/pnpm-deps-hash matching Linux
  # while fetchPnpmDeps on aarch64-darwin produces a different hash, and pass
  # the bundled wheel version so plugin `requires_hermes` gates work.
  hermesPkg = inputs.hermes-agent.packages.${system}.default.override (prev: {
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
  # Keep desktopPackage derived from the same overridden hermesPkg.
  hermesDesktopPkg = hermesPkg.hermesDesktop;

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
    #   LiteLLM (NixOS):   /var/lib/litellm/secrets.env
    #   LiteLLM (macOS):   ~/Library/Application Support/litellm/secrets.env
    #   Hermes (legion):   /var/lib/hermes/secrets.env

    # ── LiteLLM Hub (legion) ────────────────────────────────────────────────
    # Optional: leave unset for no auth over tailnet, or set to enforce a key.
    LITELLM_MASTER_KEY=
    GEMINI_API_KEY=
    OPENROUTER_API_KEY=
    OPENCODE_API_KEY=
    GROQ_API_KEY=
    NARAROUTER_API_KEY=
    TOKENROUTER_API_KEY=
    ZENMUX_API_KEY=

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
  imports = [ inputs.hermes-agent.homeManagerModules.default ];

  options.programs.ai-agents = {
    enable = mkEnableOption "Hermes Agent client tooling across all hosts";

    llmBaseUrl = mkOption {
      type = types.str;
      default = "http://127.0.0.1:8642/v1";
      description = "OpenAI-compatible local Hermes gateway API server endpoint.";
    };

    defaultModel = mkOption {
      type = types.str;
      default = "auto";
      description = "Default interactive model alias for Hermes Agent (smart router with sensitivity guardrail).";
    };

    cronModel = mkOption {
      type = types.str;
      default = "local-fast";
      description = "Default cron/heartbeat model alias for Hermes Agent (€0 local guardrail).";
    };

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
      package = hermesPkg;
      desktop = {
        enable = cfg.desktop.enable;
        package = hermesDesktopPkg;
      };
    };

    # Use upstream module for declarative plugins, MCP servers, and config.yaml.
    # Daemons stay off here (legion runs the always-on gateway via NixOS).
    services.hermes-agent = {
      enable = true;
      package = hermesPkg;
      hermesHome = hermesDir;
      gateway.enable = false;
      backend.mode = "none";

      extraPlugins = [
        pkgs.hermes-plugins.hermes-mobile-voice
        pkgs.hermes-plugins.claude-subscription-directsdk
      ];

      mcpServers.chronicle = {
        command = "chronicle";
        enabled = true;
      };

      settings = {
        model = {
          provider = "custom";
          base_url = cfg.llmBaseUrl;
          api_key = "local";
          default = cfg.defaultModel;
        };
        cron.model = cfg.cronModel;
        stt = {
          enabled = true;
          provider = "openai";
          openai = {
            base_url = "http://127.0.0.1:8642/whisper/v1";
            api_key = "local";
            model = "whisper-1";
          };
          local.model = "base";
        };
        plugins.enabled = [ "hermes-mobile-voice" ];
      };
    };

    home.packages = [ pkgs.ai-secrets-sync ];

    home.sessionVariables.HERMES_WEBAPP_URL = cfg.hermesWebappUrl;

    home.file = {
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
