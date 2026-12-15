# Client side of the local AI setup (servers: services.local-ai on the hosts),
# on Linux and macOS. Configuration only, no scripts.
#
#   profile claude local|cloud    which backend `claude` uses from now on
#   profile claude local -- claude --continue
#                                 just this session (e.g. carry a Claude session
#                                 on locally when a limit is hit)
#   opencode      OpenCode on the local models
#
# `claude` always loads ~/.claude/profile.json on top of settings.json (or
# $CLAUDE_PROFILE, which `profile ... --` sets); the profile switch
# (modules/home-manager/profile-switch) links it to an empty file (cloud) or
# to the local-model settings below.
#
# Both clients talk to http://localhost/llm, the router of services.local-ai:
# it picks a machine per session (see ../../common/local-ai.nix).
#
# Workflow: Matt Pocock's skills (flake input mattpocock-skills, in both
# Claude Code and OpenCode; `nix flake update mattpocock-skills` updates
# them). Once per repo /setup-matt-pocock-skills (picks the issue tracker:
# GitHub, or markdown files in .scratch/). Then in Claude: /grill-with-docs
# (or /grill-me for non-code plans), /to-spec, /to-tickets; and the tickets
# are implemented by /implement (one) or /implement-spec (all) — in
# OpenCode or `profile claude local -- claude` on the local model.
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
  cfg = config.programs.local-ai;
  inherit (cfg) url;
  profileLink = "${config.programs.claude-code.configDir}/profile.json";

  # Claude profiles, layered on top of settings.json.
  profiles = {
    cloud = pkgs.writeText "claude-cloud.json" "{}";
    local = pkgs.writeText "claude-local.json" (
      builtins.toJSON {
        inherit (cfg) model;
        env = {
          ANTHROPIC_BASE_URL = url;
          ANTHROPIC_AUTH_TOKEN = "local"; # takes precedence over the subscription login
          ANTHROPIC_MODEL = cfg.model;
          # Every tier and subagents on one model: a model switch on a 12 GB
          # GPU means unloading and reloading ~20 GB.
          ANTHROPIC_DEFAULT_OPUS_MODEL = cfg.model;
          ANTHROPIC_DEFAULT_SONNET_MODEL = cfg.model;
          ANTHROPIC_DEFAULT_HAIKU_MODEL = cfg.model;
          CLAUDE_CODE_SUBAGENT_MODEL = cfg.model;
          CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = "1";
          # The real window of a model Claude Code doesn't know (it would
          # assume 1M), so it compacts before llama-server rejects a request.
          CLAUDE_CODE_MAX_CONTEXT_TOKENS = toString cfg.contextSize;
          # A cold model may first load, or even download, for minutes.
          API_TIMEOUT_MS = "1800000";
        };
      }
    );
  };

  # `claude` with the active profile as an extra settings layer.
  claude = pkgs.symlinkJoin {
    name = "claude-code-${pkgs.claude-code.version}";
    inherit (pkgs.claude-code) version meta;
    paths = [ pkgs.claude-code ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/claude --add-flags '--settings "''${CLAUDE_PROFILE:-${profileLink}}"'
    '';
  };

  # ACP server for Zed, using the same profile-aware `claude` binary.
  claude-agent-acp = pkgs.claude-agent-acp.override {
    claude-code = claude;
  };

  # Status line: model, context used, subscription limits with reset times.
  #   Opus 5.5 │ ctx 22% 45k/200k │ 5h 42% ↻2h │ wk 61% ↻3d
  #   ⌂ coder │ ctx 68% 45k/65k
  statusLine = ''
    jq -r '
      def left: (. - now) | if . >= 86400 then "\(. / 86400 | floor)d" else "\(. / 3600 | floor)h" end;
      def limit($name): select(.used_percentage) | "\($name) \(.used_percentage | floor)% ↻\(.resets_at // now | left)";
      ((.context_window.current_usage // {}) | (.input_tokens // 0) + (.cache_creation_input_tokens // 0) + (.cache_read_input_tokens // 0)) as $used
      | (.context_window.context_window_size // 200000) as $size
      | [ (if $ENV.ANTHROPIC_BASE_URL then "⌂ \(.model.display_name)" else .model.display_name end),
          "ctx \($used * 100 / $size | floor)% \($used / 1000 | floor)k/\($size / 1000 | floor)k",
          (.rate_limits.five_hour // empty | limit("5h")),
          (.rate_limits.seven_day // empty | limit("wk"))
        ] | join(" │ ")'
  '';
  # The repo is a Claude Code plugin; its manifest lists the published skills
  # (skills/<category>/<name>), which OpenCode gets one by one.
  skillsRepo = inputs.mattpocock-skills;
  publishedSkills = lib.listToAttrs (
    map (
      dir: lib.nameValuePair (baseNameOf dir) "${skillsRepo}/${dir}"
    ) (lib.importJSON "${skillsRepo}/.claude-plugin/plugin.json").skills
  );

  localModel = name: output: {
    inherit name;
    tool_call = true;
    limit = {
      context = cfg.contextSize;
      inherit output;
    };
  };
in
{
  imports = [
    inputs.chronicle.homeManagerModules.default
    inputs.agentsync.homeManagerModules.default
  ];

  options.programs.local-ai = {
    enable = mkEnableOption "the claude cloud/local profiles, OpenCode and Matt Pocock's skills";

    url = mkOption {
      type = types.str;
      default = "http://localhost/llm";
      description = ''
        The local models' endpoint (without /v1): the router of
        services.local-ai, which picks a machine per session and request.
      '';
    };

    model = mkOption {
      type = types.str;
      default = "coder";
      description = "Model (catalog ID or alias) the local claude profile and OpenCode start with.";
    };

    contextSize = mkOption {
      type = types.ints.positive;
      default = 65536;
      description = "Context window of the local models (services.local-ai.models.*.contextSize).";
    };
  };

  config = mkIf cfg.enable (
    lib.mkMerge [
      {
        home.packages = [
          pkgs.jq # status line
          pkgs.antigravity-hub # Antigravity 2.0 desktop app
          claude-agent-acp # Claude Code ACP server for Zed
        ]
        ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
          pkgs.claude-desktop
        ];

        xdg.configFile = lib.mapAttrs' (
          name: file: lib.nameValuePair "claude-profiles/${name}.json" { source = file; }
        ) profiles;

        programs.profile-switch = {
          enable = true;
          switches.claude = {
            link = profileLink;
            # Stable paths home-manager keeps pointing at the current generation:
            # a link straight into the store breaks once garbage collection
            # removes an old generation, and long-running programs (chronicle's
            # drafter) would start claude with a missing settings file.
            options = lib.mapAttrs (name: _: "${config.xdg.configHome}/claude-profiles/${name}.json") profiles;
            default = "cloud";
            env = "CLAUDE_PROFILE";
          };
        };

        programs.claude-code = {
          enable = lib.mkDefault true;
          package = claude;
          # Merge into the writable settings.json, so /model, /config etc. can
          # still save there.
          mutableSettings = lib.mkDefault true;
          settings = {
            attribution = {
              commit = lib.mkDefault "";
              pr = lib.mkDefault "";
            };
            statusLine = {
              type = "command";
              command = statusLine;
              refreshInterval = 60; # reset countdowns move while idle
            };
            # Auto-compact as if the window were 200k, even on 1M models:
            # long sessions otherwise resend 300k-900k tokens every turn.
            env.CLAUDE_CODE_AUTO_COMPACT_WINDOW = lib.mkDefault "200000";
            # Org-synced plugins for non-engineering roles: their skill
            # listings cost context on every turn. Per-repo settings can
            # turn more off (see .claude/settings.json in the dotfiles).
            enabledPlugins = lib.genAttrs (map (n: "${n}@synced") [
              "gs-ae"
              "gs-ats"
              "gs-content"
              "gs-events"
              "gs-marketing"
              "gs-people"
              "gs-product"
              "gs-uidev"
              "slides-to-blog"
            ]) (_: lib.mkDefault false);
          };
          # Personal skills (plain /grill-me etc.), the same set as OpenCode.
          skills = publishedSkills;
        };

        programs.opencode = {
          enable = lib.mkDefault true;
          settings = {
            model = "local/${cfg.model}";
            small_model = "local/${cfg.model}"; # same model: no reload for titles
            # The Anthropic API, like Claude Code: passed through to llama-swap
            # untranslated. The router's key is added by the proxy.
            provider.local = {
              npm = "@ai-sdk/anthropic";
              name = "Local";
              options = {
                baseURL = "${url}/v1";
                apiKey = "local";
              };
              models = {
                coder = localModel "Qwen3.6 35B-A3B" 16384;
                flint = localModel "Recursive Flint" 16384;
                small = localModel "Qwen3.5 9B" 8192;
              };
            };
          };
          skills = publishedSkills;
        };

        programs.chronicle.enable = lib.mkDefault true;

        programs.antigravity-cli = {
          enable = lib.mkDefault true;
          mutableSettings = lib.mkDefault true;
          # By name, not store path: ~/.gemini is synced between Linux and macOS
          # (home-sync), whose store paths differ.
          mcpServers.chronicle.command = lib.mkForce "chronicle";
        };

        programs.agentsync = {
          enable = lib.mkDefault true;
          hooks.enable = lib.mkDefault false;
        };
      }

      (mkIf pkgs.stdenv.hostPlatform.isLinux {
        programs.chronicle = {
          collector = {
            enable = lib.mkDefault true;
            host = lib.mkDefault "legion";
          };
          settings = {
            maxOpenDrafts = lib.mkDefault 0;
            agent = {
              kind = lib.mkDefault "agy";
              model = lib.mkDefault "gemini-4-neon-medium";
            };
            previewDir = lib.mkDefault "/var/lib/blog-preview";
            previewURL = lib.mkDefault "https://legion.tailc4d4bc.ts.net/blog-preview";
            denylist = lib.mkDefault [ ];
          };
        };

        programs.agentsync.daemon.enable = lib.mkDefault true;
        systemd.user.services.agentsync.Unit.ConditionHost = lib.mkDefault "legion";
      })
    ]
  );
}
