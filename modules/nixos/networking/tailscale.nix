# NixOS half of services.tailscale (declared in ../common/tailscale.nix).
{ lib, config, ... }:
{
  config = lib.mkIf config.services.tailscale.enable {
    # Open tailscaled's UDP port, so peers connect directly instead of
    # through a DERP relay.
    services.tailscale.openFirewall = true;

    # Syncthing between machines (home-manager services.home-sync), reachable
    # over the tailnet only.
    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 22000 ];
  };
}
