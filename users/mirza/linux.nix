# Linux-only home-manager config. The desktop itself (mango + DMS) comes from
# the host; its per-user half is modules/home-manager/desktop/desktop.nix, on by
# default (services.desktop.useDefault).
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  hearthHost = pkgs.writeShellApplication {
    name = "hearth-host";
    runtimeInputs = with pkgs; [
      libnotify
      systemd
      xdg-utils
    ];
    text = ''
      if ! systemctl is-active --quiet hearth.service; then
        notify-send -a Hearth "Hearth service not running" "Check: systemctl status hearth.service"
        exit 1
      fi
      url="http://localhost/hearth/"
      for candidate in chromium google-chrome brave; do
        if command -v "$candidate" >/dev/null 2>&1; then
          exec "$candidate" \
            --app="$url" \
            --autoplay-policy=no-user-gesture-required \
            --webrtc-ip-handling-policy=default_public_and_private_interfaces \
            --no-first-run
        fi
      done
      exec xdg-open "$url"
    '';
  };
in
lib.mkIf pkgs.stdenv.hostPlatform.isLinux {

  home.packages = with pkgs; [
    veracrypt
    rocketchat-desktop
    hearthHost
  ];

  xdg.desktopEntries = {
    hearth = {
      name = "Hearth";
      comment = "Open Hearth E2EE local-network video calling";
      exec = "hearth-host";
      terminal = false;
      categories = [
        "Network"
        "AudioVideo"
      ];
      icon = "${inputs.hearth}/web/public/icon-512.png";
    };
  };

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
