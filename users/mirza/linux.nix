# Linux-only home-manager config. The desktop itself (mango + DMS) comes from
# the host; its per-user half is modules/home-manager/desktop.nix, on by
# default (modules.desktop.useDefault).
{
  config,
  lib,
  pkgs,
  ...
}:
lib.mkIf pkgs.stdenv.hostPlatform.isLinux {

  home.packages = with pkgs; [
    i2c-tools
    gcr_4 # GNOME keyring prompts (gcr-prompter)

    # Graphical applications (macOS equivalents in darwin.nix)
    libreoffice
    vlc
    ghostty
    veracrypt
    protonplus
    rocketchat-desktop
    kdePackages.dolphin
    kdePackages.ark
    kdePackages.filelight # disk usage (sunburst)
  ];

  # Linux-only app configs from ./.config (writable symlinks into this repo).
  xdg.configFile = config.lib.dotfiles.linkDirs [
    ./.config/dms
    ./.config/mango
  ];
}
