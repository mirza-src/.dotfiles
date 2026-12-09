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
  cfg = config.programs.nix-tools;
in
{
  options.programs.nix-tools = {
    enable = mkEnableOption "Nix optimizations and tools";
  };

  config = mkIf cfg.enable {
    environment.systemPackages = with pkgs; [
      nil
      nixd
      alejandra
      nixfmt
      home-manager
      devenv
      vulnix
      statix
      deadnix
    ];
  };
}
