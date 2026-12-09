# Legion Tower 7i case lighting: `legion-lights [on|off|toggle|status]`
# (pkgs/legion-lights) for shortcuts, and OpenRGB for picking colours.
#
# Deep sleep (S3) turns off the PSU's main rails, and the lighting
# controller runs on them, so the lights can't stay on in deep sleep; the
# BIOS has no option for it. With sleepWithLights, the machine sleeps in
# s2idle while the lights are on (rails stay up, lights stay lit) and in
# deep sleep once they're off. s2idle draws more: the GPU's slot has no
# ACPI _PR3, so the RTX 4080 only reaches D3hot, and the fans keep power.
{
  pkgs,
  lib,
  config,
  ...
}:
let
  inherit (lib) mkEnableOption mkIf;
  cfg = config.hardware.legion-lights;
in
{
  options.hardware.legion-lights = {
    enable = mkEnableOption "Legion Tower 7i case lighting control";
    sleepWithLights = mkEnableOption "s2idle instead of deep sleep while the lights are on";
  };

  config = mkIf cfg.enable {
    environment.systemPackages = [
      pkgs.legion-lights
      pkgs.openrgb
    ];

    # OpenRGB's rules give the logged-in user the controller (17ef:c955 among
    # them) for legion-lights and OpenRGB; OpenRGB warns when they're missing.
    services.udev.packages = [ pkgs.openrgb ];

    # Runs in pre-sleep.service, before systemd-sleep reads mem_sleep.
    powerManagement.powerDownCommands = mkIf cfg.sleepWithLights ''
      ${lib.getExe pkgs.legion-lights} sleep-mode > /sys/power/mem_sleep || true
    '';
  };
}
