# Shared GUI workstation applications installed on the host so every user
# has a working desktop environment out of the box.
{
  lib,
  pkgs,
  config,
  ...
}:
let
  cfg = config.programs.workstation;
  inherit (pkgs.stdenv.hostPlatform) isDarwin;
in
{
  options.programs.workstation.enable = lib.mkEnableOption "shared workstation GUI applications";

  config = lib.mkIf cfg.enable {
    environment.systemPackages =
      with pkgs;
      [
        zed-editor
        kitty
      ]
      ++ (
        if isDarwin then
          [
            firefox
            ghostty-bin
            libreoffice-bin
            vlc-bin
          ]
        else
          [
            ghostty
            libreoffice
            vlc
          ]
      );
  };
}
