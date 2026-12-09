# Sharing Nix work between the machines over the tailnet (at home that is a
# direct LAN path):
#
#   - cache: every machine serves its /nix/store as a binary cache (harmonia,
#     ../nixos/nix-share.nix and ../darwin/nix-share.nix) and substitutes
#     from the others before the public caches. Paths are signed on the fly
#     with this machine's key; only the public keys are in this repo.
#   - builder: machines hand their builds to a stronger one over SSH
#     (nix.sshServe on the builder), building locally when it is off.
#
# One-time setup per machine (as root, the key never leaves the machine):
#   nix key generate-secret --key-name <host>-1 > /etc/nix/cache-priv-key.pem
#   chmod 600 /etc/nix/cache-priv-key.pem
#   nix key convert-secret-to-public < /etc/nix/cache-priv-key.pem   # -> keys.<host>
# and on every machine that uses a builder:
#   ssh-keygen -t ed25519 -N "" -C "nix-builder@<host>" -f /etc/nix/builder_ed25519
#   # the .pub goes into the builder's services.nix-share.builder.serve.keys
{
  lib,
  config,
  hostname,
  ...
}:
let
  inherit (lib)
    filterAttrs
    mapAttrsToList
    mkEnableOption
    mkIf
    mkMerge
    mkOption
    types
    ;
  cfg = config.services.nix-share;
  peers = filterAttrs (name: key: name != hostname && key != "") cfg.cache.keys;
in
{
  options.services.nix-share = {
    cache = {
      enable = mkEnableOption "serving and sharing /nix/store between machines";

      port = mkOption {
        type = types.port;
        # Not 5000: macOS's AirPlay receiver has it.
        default = 5050;
        description = "Port the binary cache listens on (tailnet only on NixOS).";
      };

      keys = mkOption {
        type = types.attrsOf types.str;
        # Fill in from each machine (see the setup at the top).
        default = {
          legion = "";
          zephyrus = "";
          macbook-pro = "";
        };
        example = {
          legion = "legion-1:AbC...=";
        };
        description = ''
          Public signing keys of the machines' caches, by MagicDNS name. This
          machine's own entry is ignored, so every host can share one list;
          empty keys are skipped until known.
        '';
      };

      secretKeyFile = mkOption {
        type = types.str;
        default = "/etc/nix/cache-priv-key.pem";
        description = "This machine's signing key (not in the store).";
      };
    };

    builder = {
      hosts = mkOption {
        type = types.attrsOf (
          types.submodule {
            options = {
              systems = mkOption {
                type = types.listOf types.str;
                default = [ "x86_64-linux" ];
              };
              maxJobs = mkOption {
                type = types.ints.positive;
                default = 8;
              };
              speedFactor = mkOption {
                type = types.ints.positive;
                default = 4;
              };
            };
          }
        );
        default = { };
        description = "Remote builders to hand builds to, by MagicDNS name.";
      };

      sshKey = mkOption {
        type = types.str;
        default = "/etc/nix/builder_ed25519";
        description = "Private key root uses to reach the builders.";
      };

      serve = {
        enable = mkEnableOption "accepting builds from the other machines (nix.sshServe)";
        keys = mkOption {
          type = types.listOf types.str;
          default = [ ];
          description = "SSH public keys of the machines allowed to build here.";
        };
      };
    };
  };

  config = mkMerge [
    (mkIf cfg.cache.enable {
      nix.settings = {
        # Lower is preferred; cache.nixos.org is 40.
        extra-substituters = mapAttrsToList (
          name: _: "http://${name}:${toString cfg.cache.port}?priority=30"
        ) peers;
        extra-trusted-public-keys = lib.attrValues peers;
        # A machine that is off must not stall every build: give up on it
        # quickly and carry on with the next cache.
        connect-timeout = lib.mkDefault 3;
        fallback = true;
      };
    })

    (mkIf (cfg.builder.hosts != { }) {
      nix.distributedBuilds = true;
      nix.settings.builders-use-substitutes = true;
      nix.buildMachines = mapAttrsToList (name: host: {
        hostName = name;
        protocol = "ssh-ng";
        sshUser = "nix-ssh";
        inherit (host) systems maxJobs speedFactor;
        inherit (cfg.builder) sshKey;
        supportedFeatures = [
          "nixos-test"
          "benchmark"
          "big-parallel"
          "kvm"
        ];
      }) cfg.builder.hosts;

      # Builders that are off: fail fast and build locally. First contact
      # records the host key.
      programs.ssh.extraConfig = lib.concatMapStrings (name: ''
        Host ${name}
          ConnectTimeout 3
          StrictHostKeyChecking accept-new
      '') (lib.attrNames cfg.builder.hosts);
    })
  ];
}
