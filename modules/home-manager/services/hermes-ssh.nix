# Machine-to-machine SSH key pair for Hermes Agent access across all hosts.
#
# Generates an ed25519 key pair (~/.ssh/hermes-agent) if it doesn't exist,
# configures SSH to use it for Tailnet hosts (legion, zephyrus, macbook-pro),
# and provides `hermes-ssh-deploy` to authorize the public key on peer hosts.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkEnableOption mkIf;
  cfg = config.services.hermes-ssh;
  keyDir = "${config.home.homeDirectory}/.ssh";
  keyFile = "${keyDir}/hermes-agent";
  pubKeyFile = "${keyFile}.pub";

  ensureKeyScript = pkgs.writeShellScript "hermes-ssh-key-init" ''
    set -euo pipefail
    mkdir -p ${lib.escapeShellArg keyDir}
    chmod 700 ${lib.escapeShellArg keyDir}
    if [ ! -f ${lib.escapeShellArg keyFile} ] || [ ! -f ${lib.escapeShellArg pubKeyFile} ]; then
      ${pkgs.openssh}/bin/ssh-keygen -t ed25519 -f ${lib.escapeShellArg keyFile} -N "" -C "hermes-agent@dotfiles"
      chmod 600 ${lib.escapeShellArg keyFile}
      chmod 644 ${lib.escapeShellArg pubKeyFile}
    fi
  '';

  deployKeyPkg = pkgs.writeShellScriptBin "hermes-ssh-deploy" ''
    set -euo pipefail
    if [ ! -f ${lib.escapeShellArg pubKeyFile} ]; then
      echo "error: ${pubKeyFile} not found; run home-manager switch first" >&2
      exit 1
    fi
    PUBKEY=$(cat ${lib.escapeShellArg pubKeyFile})
    SELF_HOST=$(hostname -s)
    for host in legion zephyrus macbook-pro; do
      if [ "$host" = "$SELF_HOST" ]; then
        continue
      fi
      echo "Adding hermes-ssh key to $host..."
      ssh -o StrictHostKeyChecking=accept-new "$host" \
        "mkdir -p ~/.ssh && chmod 700 ~/.ssh && \
         (grep -qF '$PUBKEY' ~/.ssh/authorized_keys 2>/dev/null || \
         echo '$PUBKEY' >> ~/.ssh/authorized_keys) && \
         chmod 600 ~/.ssh/authorized_keys"
      echo "Done with $host"
    done
    echo "Key deployed to all peer machines."
  '';
in
{
  options.services.hermes-ssh = {
    enable = mkEnableOption "Hermes Agent machine-to-machine SSH access";
  };

  config = mkIf cfg.enable {
    home.activation.init-hermes-ssh = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      ${ensureKeyScript}
    '';

    home.file.".ssh/config".text = ''
      # Hermes Agent machine-to-machine access via Tailnet MagicDNS
      Host legion legion.tailc4d4bc.ts.net zephyrus zephyrus.tailc4d4bc.ts.net macbook-pro macbook-pro.tailc4d4bc.ts.net
        IdentityFile ~/.ssh/hermes-agent
        User mirza
        AddKeysToAgent yes
    '';

    home.packages = [ deployKeyPkg ];
  };
}
