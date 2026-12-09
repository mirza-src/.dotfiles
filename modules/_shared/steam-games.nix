# Games, declared: shared by the NixOS (modules/nixos/games.nix, per machine,
# every user) and Home Manager (modules/home-manager/games.nix, per user)
# modules, whose lists `steam-library-sync` merges per user (the user's own
# entry wins).
#
# - Per-game settings come from steam-config-nix (`programs.steam.config.apps`,
#   compat tool, launch options, wrappers, env, args, non-Steam apps), applied
#   while Steam is closed.
# - Every declared game gets a launcher entry that starts it through Steam,
#   with its own Steam icon.
# - Each game gets a `library`: "shared" (the default: the machine's library
#   shared with Windows, or Steam's own where there is none) or "local"
#   (Steam's own, Linux only: games that can't share data with Windows, e.g.
#   anti-cheat or Proton trouble). Shared games always run through Proton,
#   native Linux versions included, so both OSes use the same Windows files.
# - Defaults for every game: GameMode, and MangoHud loaded but hidden (Right
#   Shift+F12 shows it). No Gamescope by default: per game where it helps
#   (HDR, frame limits, scaling); MangoHud then needs its --mangoapp.
# - Installs: every listed game in no library yet is queued, and Steam
#   downloads it when it starts (into a shared library once for all users
#   who own it). Nothing is uninstalled; games a user doesn't own are just not
#   theirs to play.
#   Steam only picks up queued games at start: see `onSteamRunning`.
# - Proton prefixes stay where Steam puts them (the game's library): moving
#   them would split saves from what Steam Cloud syncs.
{
  lib,
  pkgs,
  config,
  inputs,
  ...
}:
let
  cfg = config.programs.games;

  # steam-config-nix's NixOS and Home Manager patchers share one record per
  # Steam user of the keys they manage, and each removes what the other wrote
  # (every game's launch options gone after a login). Both run this instead:
  # it patches with the machine's and the user's settings merged (the user's
  # entry wins per game), so either one writes the same, complete result.
  # Each side publishes its own settings: games.nix in nixos/, home-manager/.
  mergedPatcher = pkgs.writeShellApplication {
    name = "steam-config-patcher-merged";
    runtimeInputs = [ pkgs.jq ];
    text = ''
      files=()
      for f in /etc/steam-config-nix/patcher.json "''${XDG_CONFIG_HOME:-$HOME/.config}/steam-config-nix/patcher.json"; do
        if [ -e "$f" ]; then files+=("$f"); fi
      done
      if [ ''${#files[@]} -eq 0 ]; then files=("$1"); fi
      merged=$(mktemp --suffix=.json)
      trap 'rm -f "$merged"' EXIT
      jq -s 'reduce .[] as $c ({};
          . + ($c | with_entries(select(.value != null and .key != "apps" and .key != "nonSteamApps")))
          | .apps = ((.apps // {}) + ($c.apps // {}))
          | .nonSteamApps = ((.nonSteamApps // {}) + ($c.nonSteamApps // {})))' \
        "''${files[@]}" >"$merged"
      ${
        lib.getExe inputs.steam-config-nix.packages.${pkgs.stdenv.hostPlatform.system}.steam-config-patcher
      } "$merged"
    '';
  };
in
{
  options.programs.games = {
    enable = lib.mkEnableOption "declared games: per-game Steam settings and installs";

    proton = lib.mkOption {
      type = with lib.types; either str package;
      default = "proton_experimental";
      description = "Compatibility tool for shared games, and Steam Play's default.";
    };

    defaults = {
      wrappers = lib.mkOption {
        type = with lib.types; listOf (coercedTo package lib.getExe str);
        default = [ (lib.getExe' pkgs.gamemode "gamemoderun") ];
        defaultText = lib.literalExpression ''[ (lib.getExe' pkgs.gamemode "gamemoderun") ]'';
        description = "Wrappers for every configured game (before its own).";
      };
      env = lib.mkOption {
        type = with lib.types; attrsOf str;
        # MangoHud's Vulkan layer (in Steam's environment via programs.gaming)
        default = {
          MANGOHUD = "1";
          MANGOHUD_CONFIG = "no_display";
        };
        description = "Environment for every configured game (its own wins).";
      };
    };

    onSteamRunning = lib.mkOption {
      type = lib.types.enum [
        "wait"
        "restart"
      ];
      default = "wait";
      description = ''
        Games added while Steam runs (it only picks up queued games at start):
        "wait" queues them once it exits; "restart" closes it once no game is
        running, queues them and starts it again in the tray to download.
      '';
    };

    list = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      readOnly = true;
      internal = true;
      description = "The game list for steam-library-sync: name and library per App ID.";
    };

    syncCommand = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      internal = true;
      description = "steam-library-sync on the machine's and the user's lists (the user's wins).";
    };
  };

  # Adds `library` to each game in steam-config-nix's `apps` (submoduleWith,
  # like its own declaration, so the two merge).
  options.programs.steam.config.apps = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submoduleWith {
        modules = lib.singleton (
          { config, ... }:
          {
            options.library = lib.mkOption {
              type = lib.types.enum [
                "local"
                "shared"
              ];
              default = "shared";
              description = "Library to install the game in: the shared one (Proton; Steam's own where there is none), or Steam's own.";
            };
            options.useDefaults = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Apply `programs.games.defaults` (wrappers, env); off for tools like SteamVR.";
            };
            config = lib.mkIf cfg.enable (
              lib.mkMerge [
                (lib.mkIf config.useDefaults {
                  wrappers = lib.mkBefore cfg.defaults.wrappers;
                  env = lib.mapAttrs (_: lib.mkDefault) cfg.defaults.env;
                })
                (lib.mkIf (config.library == "shared") { compatTool = lib.mkDefault cfg.proton; })
              ]
            );
          }
        );
      }
    );
  };

  config = lib.mkIf cfg.enable {
    programs.games = {
      list = lib.mapAttrs (_: app: { inherit (app) name library; }) (
        lib.filterAttrs (_: app: app.enable) config.programs.steam.config.apps
      );
      syncCommand = lib.concatStringsSep " " (
        [ (lib.getExe pkgs.steam-library-sync) ]
        ++ lib.optional (cfg.onSteamRunning == "restart") "-restart"
        ++ [
          "/etc/steam-games.json"
          "~/.config/steam-games/games.json"
        ]
      );
    };

    programs.steam.config = {
      enable = true;
      defaultCompatTool = cfg.proton;
      package = mergedPatcher;
      # A launcher entry for every declared game, with its own Steam icon
      # (once Steam has it in its library cache).
      desktopEntries.enable = true;
    };
  };
}
