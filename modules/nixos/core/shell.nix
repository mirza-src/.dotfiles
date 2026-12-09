# NixOS half of programs.shell (declared in ../common/shell.nix): zsh as every
# user's login shell.
{
  lib,
  pkgs,
  config,
  ...
}:
{
  config = lib.mkIf config.programs.shell.enable {
    users.defaultUserShell = pkgs.zsh;
  };
}
