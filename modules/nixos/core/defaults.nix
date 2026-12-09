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

    # sudo also accepts a key from the SSH agent forwarded by the caller, if
    # it is one of the user's authorized keys (common/defaults.nix). This
    # lets `deploy` (flake.nix, ssh -A) switch the system without a password.
    # Locally too: any shell with SSH_AUTH_SOCK on that agent (the Bitwarden
    # one by default) gets sudo through it, whenever the agent hands out the key.
    security.pam.sshAgentAuth.enable = true;
    security.pam.services.sudo.sshAgentAuth = true;

    programs.nix-ld.enable = true;
    programs.nix-ld.libraries = with pkgs; [
      libGL
    ];
  };
}
