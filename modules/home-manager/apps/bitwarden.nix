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
          # Tray icon, start hidden in it, close to it; start at login (the
          # entry itself is below); browser integration (writes the Firefox
          # native-messaging manifest on start); "Unlock with system
          # authentication", prompted for on launch. Unlocking with it after
          # an app restart still needs "Require password on app start" turned
          # off once in the app: that enrolls the vault key (needs it unlocked).
          ${lib.getExe pkgs.jq} '
            .global_desktopSettings_sshAgentEnabled = true
            | .global_desktopSettings_trayEnabled = true
            | .global_desktopSettings_startToTray = true
            | .global_desktopSettings_closeToTray = true
            | .global_desktopSettings_openAtLogin = true
            | .global_desktopSettings_browserIntegrationEnabled = true
            | reduce ((.global_account_accounts // {}) | keys[]) as $id (.;
                .["user_\($id)_desktopSettings_sshAgentRememberAuthorizations"] = "rememberUntilLock"
                | .["user_\($id)_biometricSettings_biometricUnlockEnabled"] = true
                | .["user_\($id)_biometricSettings_promptAutomatically"] = true
              )
          ' "$bw_file" > "$bw_tmp"
          if ! cmp -s "$bw_tmp" "$bw_file"; then
            mv -f "$bw_tmp" "$bw_file"
          fi
        )
      fi
    '';

    # Start at login. Bitwarden writes this entry itself with its store path
    # baked in (stale after an update), so own it. It starts after DMS: a tray
    # icon registered before the StatusNotifierWatcher exists never shows.
    xdg.configFile = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
      "autostart/bitwarden.desktop" = {
        force = true;
        text = ''
          [Desktop Entry]
          Type=Application
          Name=Bitwarden
          Exec=${lib.getExe' pkgs.bitwarden-desktop "bitwarden"} --autostart
          StartupNotify=false
          Terminal=false
        '';
      };
      "systemd/user/app-bitwarden@autostart.service.d/after-shell.conf".text = ''
        [Unit]
        After=dms.service
      '';
    };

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
