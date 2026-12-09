# Fleet deployment wrapper (`deploy .#<host>`) and binary cache sync tools.
{
  lib,
  pkgs,
  config,
  ...
}:
let
  cfg = config.programs.deploy;
in
{
  options.programs.deploy.enable = lib.mkEnableOption "deploy-rs wrapper and cachix sync tools";

  config = lib.mkIf cfg.enable {
    home.packages = with pkgs; [
      # `deploy .#<host>`: switch machines (flake.nix deploy.nodes). Flakes
      # evaluate purely, so the nodes can't name the user running it: the
      # wrapper passes it as --ssh-user (which the home profile activates as)
      # unless one is given.
      (writeShellScriptBin "deploy" ''
        for arg in "$@"; do
          case $arg in --ssh-user | --ssh-user=*) exec ${deploy-rs}/bin/deploy "$@" ;; esac
        done
        exec ${deploy-rs}/bin/deploy --ssh-user "$(id -un)" "$@"
      '')
      cachix
      cachix-sync # pushes what this machine built to the mirza cache
    ];
  };
}
