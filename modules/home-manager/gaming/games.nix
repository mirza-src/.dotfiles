# This user's own games (see ../steam-games.nix), on every Linux machine they
# use; merged with the machine's list (modules/nixos/games.nix), this one
# winning per game. "shared" games go to the machine's shared library, or
# Steam's own where it has none.
{
  lib,
  pkgs,
  config,
  inputs,
  ...
}:
let
  cfg = config.programs.games;
in
{
  imports = [
    inputs.steam-config-nix.homeModules.default
    ../../_shared/steam-games.nix
  ];

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isLinux) {
    xdg.configFile."steam-games/games.json".text = builtins.toJSON { apps = cfg.list; };

    # Fails until this user has started Steam once; skip until then.
    systemd.user.services.steam-config-patcher.Service.ExecCondition =
      "${pkgs.runtimeShell} -c 'test -d \"$HOME/.local/share/Steam\"'";

    # This user's settings, for the merged patcher (../steam-games.nix).
    xdg.configFile."steam-config-nix/patcher.json".source = lib.last (
      lib.splitString " " (
        lib.head (lib.toList config.systemd.user.services.steam-config-patcher.Service.ExecStart)
      )
    );

    systemd.user.services.steam-library-sync = {
      Unit = {
        Description = "Steam libraries and game installs";
        X-Restart-Triggers = [
          config.xdg.configFile."steam-games/games.json".text
          cfg.syncCommand
        ];
      };
      Service = {
        Type = "exec";
        ExecStart = cfg.syncCommand;
      };
      Install.WantedBy = [ "default.target" ];
    };
  };
}
