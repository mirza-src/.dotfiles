# Key-only SSH defaults shared across NixOS and macOS when OpenSSH is enabled.
{
  lib,
  pkgs,
  config,
  ...
}:
let
  inherit (pkgs.stdenv.hostPlatform) isDarwin;
in
{
  config = lib.mkIf config.services.openssh.enable {
    services.openssh =
      if isDarwin then
        {
          extraConfig = lib.mkDefault ''
            PasswordAuthentication no
            KbdInteractiveAuthentication no
            PermitRootLogin no
          '';
        }
      else
        {
          settings = {
            PasswordAuthentication = lib.mkDefault false;
            KbdInteractiveAuthentication = lib.mkDefault false;
            PermitRootLogin = lib.mkDefault "no";
          };
        };
  };
}
