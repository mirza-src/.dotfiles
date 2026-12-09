# Bitwarden desktop + CLI, SSH agent settings, and profile-switch integration.
{
  lib,
  pkgs,
  config,
  ...
}:
let
  cfg = config.programs.bitwarden;
in
{
  options.programs.bitwarden.enable = lib.mkEnableOption "Bitwarden desktop, CLI, and SSH agent switch";

  config = lib.mkIf cfg.enable {
    home.packages = with pkgs; [
      bitwarden-desktop
      bitwarden-cli
    ];

    # Bitwarden's data.json mixes UI settings with the encrypted vault/tokens,
    # so keep it local and merge only our non-secret SSH agent settings in place.
    home.activation.bitwardenSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      if [[ ! -v DRY_RUN ]]; then
        bw_file="${
          if pkgs.stdenv.hostPlatform.isDarwin then
            "${config.home.homeDirectory}/Library/Application Support"
          else
            config.xdg.configHome
        }/Bitwarden/data.json"
        mkdir -p "$(dirname "$bw_file")"
        if [ ! -s "$bw_file" ]; then
          printf '{}\n' > "$bw_file"
          chmod 0600 "$bw_file"
        fi
        (
          bw_tmp="$(mktemp "$(dirname "$bw_file")/.data.json.XXXXXX")"
          trap 'rm -f "$bw_tmp"' EXIT
          chmod 0600 "$bw_tmp"
          ${lib.getExe pkgs.jq} '
            .global_desktopSettings_sshAgentEnabled = true
            | reduce ((.global_account_accounts // {}) | keys[]) as $id (.;
                .["user_\($id)_desktopSettings_sshAgentRememberAuthorizations"] = "rememberUntilLock"
              )
          ' "$bw_file" > "$bw_tmp"
          if ! cmp -s "$bw_tmp" "$bw_file"; then
            mv -f "$bw_tmp" "$bw_file"
          fi
        )
      fi
    '';

    # SSH agent: one stable socket (~/.ssh/agent.sock) for every shell and GUI
    # app, linked to the chosen agent with `profile ssh <agent>`.
    services.ssh-agent.enable = lib.mkDefault true;
    programs.profile-switch = {
      enable = lib.mkDefault true;
      switches.ssh = {
        link = "${config.home.homeDirectory}/.ssh/agent.sock";
        default = lib.mkDefault "bitwarden";
        env = "SSH_AUTH_SOCK";
        kind = "socket";
        session = true;
        options.bitwarden = "${config.home.homeDirectory}/.bitwarden-ssh-agent.sock";
        # Plain OpenSSH agent (systemd on Linux, launchd on macOS). Expanded at
        # runtime: the socket lives in a per-user temp dir.
        options.local =
          if pkgs.stdenv.hostPlatform.isDarwin then
            "$(${lib.getExe pkgs.getconf} DARWIN_USER_TEMP_DIR)/${config.services.ssh-agent.socket}"
          else
            "$XDG_RUNTIME_DIR/${config.services.ssh-agent.socket}";
      };
    };
  };
}
