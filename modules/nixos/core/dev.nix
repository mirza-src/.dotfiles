# NixOS half of programs.dev: C/C++ compiler toolchain (macOS uses Apple CLT).
{
  lib,
  pkgs,
  config,
  ...
}:
{
  config = lib.mkIf config.programs.dev.enable {
    environment.systemPackages = with pkgs; [
      gcc
      gnumake
    ];
  };
}
