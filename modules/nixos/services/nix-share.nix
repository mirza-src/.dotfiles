# NixOS half of services.nix-share (declared in ../common/nix-share.nix):
# harmonia serves the store on the tailnet, nix.sshServe takes builds.
{ lib, config, ... }:
let
  cfg = config.services.nix-share;
in
{
  config = lib.mkMerge [
    (lib.mkIf cfg.cache.enable {
      services.harmonia.cache = {
        enable = true;
        signKeyPaths = [ cfg.cache.secretKeyFile ];
        settings = {
          bind = "[::]:${toString cfg.cache.port}";
          priority = 30;
        };
      };
      networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ cfg.cache.port ];
    })

    (lib.mkIf cfg.builder.serve.enable {
      # User nix-ssh, restricted to the Nix daemon protocol and trusted, so
      # the builds it sends are accepted without signatures. sshd is only
      # reachable on the tailnet and the LAN (openssh's firewall rule).
      nix.sshServe = {
        enable = true;
        protocol = "ssh-ng";
        write = true;
        trusted = true;
        inherit (cfg.builder.serve) keys;
      };
    })
  ];
}
