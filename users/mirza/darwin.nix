# macOS-only home-manager config (standalone home-manager now; nix-darwin
# can import this user's config later). Everything cross-platform is in
# ./default.nix; this holds macOS builds and macOS paths.
{
  config,
  lib,
  pkgs,
  ...
}:
lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
  targets.darwin.defaults."com.apple.dock".persistent-apps = [
    "/Applications/Nix Apps/Firefox.app"
    "/Applications/Nix Apps/Zed.app"
    "/Applications/Nix Apps/kitty.app"
    "${config.home.homeDirectory}/Applications/Home Manager Apps/Slack.app"
  ];

  # The Dock only rereads its settings on restart: restart it when the app
  # list changed since the last switch.
  home.activation.restartDock =
    let
      apps = builtins.hashString "sha256" (
        builtins.toJSON config.targets.darwin.defaults."com.apple.dock".persistent-apps
      );
    in
    lib.hm.dag.entryAfter [ "setDarwinDefaults" ] ''
      dockStamp="${config.xdg.stateHome}/home-manager/dock-apps"
      if [[ ! -v DRY_RUN ]] && [[ "$(cat "$dockStamp" 2>/dev/null)" != "${apps}" ]]; then
        /usr/bin/killall Dock || true
        mkdir -p "$(dirname "$dockStamp")"
        echo "${apps}" > "$dockStamp"
      fi
    '';

  # Not available on macOS: veracrypt, rocketchat-desktop, Dolphin/Ark,
  # i2c-tools, eduvpn-client, ungoogled-chromium.
}
