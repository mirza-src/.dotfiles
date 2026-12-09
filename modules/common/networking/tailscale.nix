# Tailscale on NixOS and macOS (extends upstream services.tailscale). Joins this
# machine to the tailnet, so its services (services.reverse-proxy) are
# reachable from the other machines, on the LAN and remotely, by their
# MagicDNS names (zephyrus, macbook-pro).
#
# tailscaled starts at boot on both (systemd / launchd) and reconnects by
# itself. Only the very first time, to log the machine in once:
#   sudo tailscale up
{ lib, ... }:
{
  options.services.tailscale.tailnetDomain = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = "tailc4d4bc.ts.net";
    example = "tail1234.ts.net";
    description = ''
      The tailnet's DNS name (admin console > DNS, or
      `tailscale status --json | jq -r .MagicDNSSuffix`). With it, the
      reverse proxy serves https://<host>.<tailnetDomain> with a certificate from
      Tailscale (enable "HTTPS Certificates" on that page first).
    '';
  };
}
