{ lib, config, ... }:
let
  inherit (lib)
    mkEnableOption
    mkIf
    ;
  cfg = config.boot.silent;
in
{
  options.boot.silent = {
    enable = mkEnableOption "silent boot (Plymouth, no console output)";
  };

  config = mkIf cfg.enable {
    boot.plymouth.enable = true;
    boot.loader.timeout = lib.mkDefault 0;
    boot.consoleLogLevel = 0;
    boot.loader.systemd-boot.consoleMode = "2";
    boot.kernelParams = [
      "quiet"
      "splash"
      # Let Plymouth draw on the firmware framebuffer right away instead of
      # waiting for a real GPU driver. Needed when the panel is on a GPU whose
      # driver is not in the initrd (NVIDIA with the BIOS in dGPU mode): the
      # splash otherwise goes to the AMD GPU, which has no panel attached.
      "plymouth.use-simpledrm"
      "rd.systemd.show_status=false"
      "rd.udev.log_level=3"
      "udev.log_priority=3"
      "boot.shell_on_fail"
    ];
  };
}
