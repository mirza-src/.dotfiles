# Games for every user of this machine (see ../steam-games.nix), plus the
# machine's shared Steam library. Users add their own in Home Manager
# (modules/home-manager/games.nix); both lists merge per user.
{
  lib,
  pkgs,
  config,
  inputs,
  ...
}:
let
  cfg = config.programs.games;
  normalUsers = lib.filter (user: user.isNormalUser) (lib.attrValues config.users.users);
in
{
  imports = [
    inputs.steam-config-nix.nixosModules.default
    ../../_shared/steam-games.nix
  ];

  options.programs.games.sharedLibrary = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    example = "/mnt/shared/Games/SteamLibrary";
    description = "Steam library shared with Windows, for games with `library = \"shared\"`.";
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.programs.steam.enable;
        message = "programs.games needs Steam (programs.steam, programs.gaming).";
      }
    ];

    environment.etc."steam-games.json".text = builtins.toJSON {
      libraries = lib.optionalAttrs (cfg.sharedLibrary != null) { shared = cfg.sharedLibrary; };
      apps = cfg.list;
    };

    # The patcher runs for every normal user and fails (failing the whole
    # activation) for one who never started Steam; skip those until they do.
    systemd.services."steam-config-patcher@".serviceConfig.ExecCondition =
      "${pkgs.runtimeShell} -c 'test -d \"$HOME/.local/share/Steam\"'";

    # This machine's settings, for the merged patcher (../steam-games.nix).
    environment.etc."steam-config-nix/patcher.json".source = lib.last (
      lib.splitString " " (
        lib.head (lib.toList config.systemd.services."steam-config-patcher@".serviceConfig.ExecStart)
      )
    );

    # Per user like steam-config-nix's patcher: at boot and on every change of
    # this machine's list; waits while that user's Steam runs.
    systemd.services."steam-library-sync@" = {
      description = "Steam libraries and game installs for %i";
      restartTriggers = [
        config.environment.etc."steam-games.json".text
        cfg.syncCommand
      ];
      path = [ config.programs.steam.package ]; # steam -shutdown for "restart"
      serviceConfig = {
        Type = "exec";
        User = "%i";
        Group = "users";
        ExecStart = cfg.syncCommand;
      };
    };
    systemd.targets.multi-user.wants = map (
      user: "steam-library-sync@${user.name}.service"
    ) normalUsers;

    # Keep Proton compatdata per-user on Linux (NTFS breaks Wine/Proton symlinks
    # and colons, Wine requires prefix UID == caller UID, and flat save folders
    # would collide across users). Bind-mounted inside each user's Steam bwrap
    # sandbox rather than symlinked: Steam Cloud rejects symlinks that resolve
    # outside the library folder.
    programs.gaming.steamPreBwrapCmds = lib.mkIf (cfg.sharedLibrary != null) ''
      mkdir -p "$HOME/.local/share/Steam/steamapps/compatdata"
      if [ -d ${lib.escapeShellArg "${cfg.sharedLibrary}/steamapps"} ]; then
        mkdir -p ${lib.escapeShellArg "${cfg.sharedLibrary}/steamapps/compatdata"}
      fi
    '';
    programs.gaming.steamBwrapArgs = lib.optionals (cfg.sharedLibrary != null) [
      "--bind-try"
      "\"\$HOME/.local/share/Steam/steamapps/compatdata\""
      (lib.escapeShellArg "${cfg.sharedLibrary}/steamapps/compatdata")
    ];
  };
}
