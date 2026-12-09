{
  lib,
  pkgs,
  config,
  ...
}:
let
  inherit (lib)
    mkEnableOption
    mkIf
    ;
  cfg = config.programs.vpn;
in
{
  options.programs.vpn = {
    enable = mkEnableOption "VPN tools";
  };

  config = mkIf cfg.enable {
    home.packages =
      with pkgs;
      [
        proton-vpn
      ]
      ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [ eduvpn-client ];
  };
}
