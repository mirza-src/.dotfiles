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
  cfg = config.hardware.gpu;
in
{
  options.hardware.gpu = {
    enable = mkEnableOption "general GPU tools and settings";
  };

  config = mkIf cfg.enable {
    services.lact.enable = true;
    environment.systemPackages = with pkgs; [
      nvtop
    ];
    hardware.graphics = {
      enable = true;
      enable32Bit = true;
    };
  };
}
