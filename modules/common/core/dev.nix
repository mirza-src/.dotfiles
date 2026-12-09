# Shared development toolchains and CLIs available to all users on every host.
{
  lib,
  pkgs,
  config,
  ...
}:
let
  cfg = config.programs.dev;
in
{
  options.programs.dev = {
    enable = lib.mkEnableOption "shared development toolchains and CLIs";

    nixTools.enable = lib.mkEnableOption "Nix language server, formatter, and linters" // {
      default = true;
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages =
      with pkgs;
      [
        # Languages and build tools (gcc/gnumake added in nixos/core/dev.nix)
        python3
        go
        nodejs
        cmake
        pkg-config

        # CLI & Kubernetes baseline
        gh
        kubectl
        kubectx
        kubernetes-helm
        k9s
      ]
      ++ lib.optionals cfg.nixTools.enable [
        nixd
        nixfmt
        statix
        deadnix
        devenv
        home-manager
        vulnix
      ];
  };
}
