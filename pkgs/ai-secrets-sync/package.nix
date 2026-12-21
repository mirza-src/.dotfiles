{
  lib,
  writeShellApplication,
  bitwarden-cli,
  coreutils,
  jq,
  ...
}:
writeShellApplication {
  name = "ai-secrets-sync";
  runtimeInputs = [
    bitwarden-cli
    coreutils
    jq
  ];
  text = builtins.readFile ./ai-secrets-sync.sh;
  meta = {
    description = "Sync LiteLLM and Hermes Agent runtime secrets from Bitwarden";
    mainProgram = "ai-secrets-sync";
    platforms = lib.platforms.unix;
  };
}
