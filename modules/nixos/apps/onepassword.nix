# NixOS half of programs.onepassword (declared in ../common/onepassword.nix):
# let the primary user unlock 1Password with system authentication.
{ lib, config, ... }:
{
  config = lib.mkIf config.programs.onepassword.enable {
    programs._1password-gui.polkitPolicyOwners = [ config.host.primaryUser ];
  };
}
