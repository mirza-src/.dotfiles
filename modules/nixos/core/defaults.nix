# nixos half of the host defaults; the shared half (nix settings, overlays,
# hostname, nh) is ../../common/core/defaults.nix, which declares `host`.
{
  lib,
  pkgs,
  config,
  ...
}:
let
  cfg = config.host;

  pamSudoNonInteractiveSsh = pkgs.writeShellApplication {
    name = "pam-sudo-noninteractive-ssh";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      # Succeed (exit 0) only when sudo is invoked from a non-interactive SSH
      # session (no TTY, and sshd / sshd-session in the ancestor process tree).
      # Any other caller exits 1 so PAM skips pam_ssh_agent_auth and falls
      # through to password (or biometric) auth.
      case "''${PAM_TTY:-}" in
        "" | unknown) ;;
        *) exit 1 ;;
      esac

      pid=$PPID
      while [[ "$pid" =~ ^[0-9]+$ ]] && (( pid > 1 )); do
        exe=$(readlink "/proc/$pid/exe" 2>/dev/null || true)
        exe=''${exe% (deleted)}
        case "$exe" in
          /nix/store/*-openssh-*/bin/sshd \
          | /nix/store/*-openssh-*/sbin/sshd \
          | /nix/store/*-openssh-*/libexec/sshd-session)
            exit 0
            ;;
        esac

        read -r stat < "/proc/$pid/stat" 2>/dev/null || exit 1
        rest=''${stat##*\) }
        read -r _ ppid _ <<< "$rest"
        if [[ ! "$ppid" =~ ^[0-9]+$ ]] || (( ppid == pid )); then
          exit 1
        fi
        pid=$ppid
      done

      exit 1
    '';
  };
in
{
  config = lib.mkIf cfg.enable {
    i18n.defaultLocale = lib.mkDefault "en_US.UTF-8";
    services.xserver.xkb.layout = lib.mkDefault "us";
    time.timeZone = lib.mkDefault null;
    services.automatic-timezoned.enable = lib.mkDefault true;

    services.printing.enable = lib.mkDefault true;
    services.fwupd.enable = lib.mkDefault true;
    networking.wireguard.enable = lib.mkDefault true;
    networking.networkmanager.enable = lib.mkDefault true;

    programs.vim.enable = lib.mkDefault true;
    programs.git.enable = lib.mkDefault true;

    services.avahi = {
      enable = lib.mkDefault true;
      # Forcefully nullify the legacy options to stop upstream modules from triggering warnings
      publish.enable = lib.mkDefault null;
      publish.userServices = lib.mkDefault null;
      settings.publish = {
        disable-publishing = lib.mkDefault false;
        publish-addresses = lib.mkDefault true;
        disable-user-service-publishing = lib.mkDefault false;
      };
    };

    boot.supportedFilesystems = [ "ntfs" ];

    # Keep /boot (4 GB ESP) from filling up.
    boot.loader.systemd-boot.configurationLimit = lib.mkDefault 5;

    # Leave the firmware's boot list alone: the firmware boots systemd-boot
    # through its own "UEFI OS" entry for \EFI\BOOT\BOOTX64.EFI (which bootctl
    # installs either way), so no stale "Linux Boot Manager" entries pile up.
    # With Windows on another disk (legion), keep "UEFI OS" first in the BIOS
    # boot order; a Windows update can put "Windows Boot Manager" back first.
    boot.loader.efi.canTouchEfiVariables = lib.mkDefault false;

    # Display name (AirDrop, Bluetooth, GNOME/KDE): systemd's pretty hostname.
    environment.etc."machine-info".text = ''
      PRETTY_HOSTNAME="${cfg.displayName}"
    '';

    services.logind.settings.Login = {
      HandlePowerKey = "hibernate";
      # Sleep first, hibernate after systemd.sleep HibernateDelaySec; falls back
      # to plain suspend where hibernation is not available.
      HandleSuspendKey = "suspend-then-hibernate";
      HandleLidSwitch = "suspend-then-hibernate";
      HandleLidSwitchDocked = "ignore";
      HandleLidSwitchExternalPower = "ignore";
    };
    services.accounts-daemon.enable = true;
    environment.systemPackages = with pkgs; [
      # Hardware & device management
      lshw
      pciutils
      usbutils
      i2c-tools

      # Networking diagnostics
      dnsutils
      tcpdump

      # Disk & encryption management
      libbde
      cryptsetup
      dislocker
      gparted
    ];

    # GitHub token for fetchFromGitHub { private = true; } sources. Builds run
    # in the daemon, so it needs it, not your shell. "-": optional file.
    # Needed by: opsctl (nix-gs)
    # 1. Open the link, then Repository access -> Only select repositories ->
    #    the repos above (the URL can't pre-select them), Generate:
    #    https://github.com/settings/personal-access-tokens/new?name=nix-daemon&description=nix-daemon%20private%20sources&target_name=giantswarm&expires_in=90&contents=read
    # 2. read -rs "token?Token: " && printf 'NIX_GITHUB_PRIVATE_USERNAME=%s\nNIX_GITHUB_PRIVATE_PASSWORD=%s\n' \
    #      "$(gh api user -q .login)" "$token" | sudo sh -c 'umask 077; cat > /etc/nix/github-private.env'
    #    Or skip 1 and use your gh login (full access, no expiry): token=$(gh auth token)
    # 3. sudo systemctl restart nix-daemon
    systemd.services.nix-daemon.serviceConfig.EnvironmentFile = "-/etc/nix/github-private.env";

    # sudo accepts a forwarded SSH agent key (common/core/defaults.nix), gated
    # to non-interactive SSH sessions (no TTY + sshd ancestor) so `deploy`
    # (`ssh -A`) stays passwordless while interactive sessions (local and SSH)
    # and local non-interactive shells fall through to normal authentication.
    security.pam.sshAgentAuth.enable = true;
    security.pam.services.sudo.sshAgentAuth = true;
    security.pam.services.sudo.rules.auth.ssh_agent_auth_noninteractive_only = {
      enable = config.security.pam.services.sudo.rules.auth.ssh_agent_auth.enable;
      order = config.security.pam.services.sudo.rules.auth.ssh_agent_auth.order - 1;
      control = "[success=ignore default=1]";
      modulePath = "${config.security.pam.package}/lib/security/pam_exec.so";
      args = [
        "quiet"
        # As root: sshd's /proc/<pid>/exe is unreadable to the calling user.
        "seteuid"
        (lib.getExe pamSudoNonInteractiveSsh)
      ];
    };

    programs.nix-ld.enable = true;
    programs.nix-ld.libraries = with pkgs; [
      libGL
    ];
  };
}
