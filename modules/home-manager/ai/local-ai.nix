# Client side of the Tailnet Hybrid AI setup (direct local Tailnet nodes),
# on Linux and macOS. Configuration only, no scripts.
#
#   claude                        Claude Code (work account)
#   opencode                      OpenCode talking directly to Tailnet local nodes
#
# Workflow: Matt Pocock's skills (flake input mattpocock-skills, in both
# Claude Code and OpenCode; `nix flake update mattpocock-skills` updates
# them). Once per repo /setup-matt-pocock-skills (picks the issue tracker:
# GitHub, or markdown files in .scratch/). Then in Claude: /grill-with-docs
# (or /grill-me for non-code plans), /to-spec, /to-tickets; and the tickets
# are implemented by /implement (one) or /implement-spec (all) — in OpenCode
# or Claude Code.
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

  # Single vendor-agnostic global rules file linked into every coding agent.
  # Mutable out-of-store symlink so edits land directly in ~/.dotfiles;
  # home-sync ignores HM-managed links in ~/.claude and ~/.gemini, agentsync
  # preserves symlinks, and Antigravity deduplicates links by resolved path.
  globalRules = config.lib.dotfiles.mkMutableSymlink ../../../users/mirza/.config/opencode/AGENTS.md;
  claudeConfigRel = lib.removePrefix "${config.home.homeDirectory}/" config.programs.claude-code.configDir;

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

  mkModel = name: context: output: {
    inherit name;
    tool_call = true;
    limit = {
      inherit context output;
    };
  };
in
{
  imports = [
    inputs.chronicle.homeManagerModules.default
    inputs.agentsync.homeManagerModules.default
  ];

  options.programs.local-ai = {
    enable = mkEnableOption "OpenCode, Claude Code (work), Antigravity, and Matt Pocock's skills";

    url = mkOption {
      type = types.str;
      default = "http://127.0.0.1:8080";
      description = ''
        Local loopback OpenAI-compatible router endpoint (without /v1) aggregating all Tailnet nodes.
      '';
    };

    apiKey = mkOption {
      type = types.str;
      default = "local";
      description = "API key for the local Tailnet inference node (placeholder when auth is disabled).";
    };
  };

  config = mkIf cfg.enable (
    lib.mkMerge [
      {
        home.packages = [
          pkgs.jq # status line
          pkgs.antigravity-hub # Antigravity 2.0 desktop app
          pkgs.claude-agent-acp # Claude Code ACP server for Zed
        ]
        ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
          pkgs.claude-desktop
        ];

        home.file = {
          "${claudeConfigRel}/CLAUDE.md".source = globalRules;
          ".gemini/config/AGENTS.md".source = globalRules;
          ".gemini/GEMINI.md".source = globalRules;
          ".codex/AGENTS.md".source = globalRules;
        };

        xdg.configFile."opencode/AGENTS.md".source = globalRules;

        programs.claude-code = {
          enable = lib.mkDefault true;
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
            model = "local/qwen3.6-35b-a3b";
            small_model = "local/qwen3.5-9b";
            provider = {
              local = {
                npm = "@ai-sdk/openai-compatible";
                name = "Local";
                options = {
                  baseURL = "${url}/v1";
                  inherit (cfg) apiKey;
                };
                models = {
                  "qwen3.6-35b-a3b" = mkModel "Qwen3.6 35B-A3B (legion)" 131072 16384;
                  "qwen3.5-9b" = mkModel "Qwen3.5 9B (zephyrus)" 65536 16384;
                  "gemma-4-31b" = mkModel "Gemma 4 31B (macbook-pro)" 131072 16384;
                };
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
            notesRepo = lib.mkDefault "${config.home.homeDirectory}/.local/share/chronicle/notes";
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
