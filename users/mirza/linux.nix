# Linux-only home-manager config. The desktop itself (mango + DMS) comes from
# the host; its per-user half is modules/home-manager/desktop/desktop.nix, on by
# default (services.desktop.useDefault).
{
  config,
  lib,
  pkgs,
  ...
}:
lib.mkIf pkgs.stdenv.hostPlatform.isLinux {

  home.packages = with pkgs; [
    veracrypt
    rocketchat-desktop
  ];

  # Linux-only app configs from ./.config (writable symlinks into this repo).
  xdg.configFile = config.lib.dotfiles.linkDirs [
    ./.config/dms
    ./.config/mango
  ];

  # My games on every machine (modules/home-manager/gaming/games.nix), on top
  # of the machine's own list; shared with Windows unless library = "local".
  programs.games = {
    enable = true;
    onSteamRunning = "restart";
  };
}
