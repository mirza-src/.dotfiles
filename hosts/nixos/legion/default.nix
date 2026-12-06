# Lenovo Legion Tower 7i: i7-13700KF (no iGPU), RTX 4080, 64 GB.
# NixOS on the 4TB NVMe (moved over from zephyrus), Windows on the 2TB.
{
  pkgs,
  inputs,
  ...
}:
{
  imports = [
    ./programs.nix
    ./users.nix
    ./sunshine.nix

    ./hardware-configuration.nix

    inputs.nixos-hardware.nixosModules.common-pc
    inputs.nixos-hardware.nixosModules.common-pc-ssd
    inputs.nixos-hardware.nixosModules.common-cpu-intel-cpu-only
  ];

  boot.kernelParams = [
    "kvm.enable_virt_at_load=0"
  ];

  # Swap file (no hibernation here: modules.windows.shares). The same file zephyrus
  # used on this disk, so it isn't recreated.
  swapDevices = [
    {
      device = "/swap/swapfile";
      size = 40 * 1024; # MiB
    }
  ];

  services.printing.enable = true;
  services.fwupd.enable = true;
  networking.wireguard.enable = true;
  networking.networkmanager.enable = true;
  networking.networkmanager.plugins = with pkgs; [
    networkmanager-openconnect
  ];

  # The disk was installed as zephyrus with 26.11; don't bump.
  system.stateVersion = "26.11";

  modules.defaults = {
    enable = true;
    primaryUser = "mirza";
    displayName = "Legion Tower 7i";
  };
  modules.shell.enable = true;
  modules.nix.enable = true;
  services.rke2.enable = false;
  modules.k3s.enable = false;

  modules.locale = "en_US.UTF-8";
  services.xserver.xkb.layout = "us";
  time.timeZone = null;
  services.automatic-timezoned.enable = true;

  modules.audio.enable = true;
  modules.bluetooth.enable = true;
  modules.gpu.nvidia.enable = true;
  # legion-lights toggle; sleeps in s2idle while lit (modules/nixos/legion-lights.nix)
  modules.legion-lights = {
    enable = true;
    sleepWithLights = true;
  };
  modules.onepassword.enable = true;
  modules.gaming.enable = true;
  # Windows on the other NVMe (modules/nixos/windows.nix).
  modules.windows = {
    mounts.ntfs.windows.device = "/dev/disk/by-uuid/5CB0D388B0D366D4"; # /mnt/windows
    shares.btrfs.shared = {
      device = "/dev/disk/by-uuid/0b6fb315-7bb0-4d45-8283-87633dcb0a75"; # the system filesystem
      subvolumeId = 264; # @shared at /mnt/shared (`btrfs subvolume list /`)
    };
  };
  # Games and their Steam settings (modules/nixos/games.nix), by Steam App ID
  # (store page URL). Shared with Windows through Proton unless library =
  # "local" (anti-cheat, Proton trouble).
  modules.games = {
    enable = true;
    sharedLibrary = "/mnt/shared/Games/SteamLibrary";
    onSteamRunning = "restart";
  };
  programs.steam.config.apps = {
    "275850".name = "No Man's Sky";
    "728880".name = "Overcooked! 2";
    "3527290".name = "PEAK";
    "1091500".name = "Cyberpunk 2077";
    # Free VR tests for the PS VR2; no MangoHud in VR.
    "837380" = {
      name = "DeoVR";
      env.MANGOHUD = "0";
    };
    "1114420" = {
      name = "PLAY'A VR Video Player";
      env.MANGOHUD = "0";
      # Its installer leaves the 2015 C++ runtime, on which its renderer
      # (built with a newer one) crashes at start.
      winetricks = [ "vcrun2022" ];
    };
    "868020" = {
      name = "Aperture Hand Lab";
      env.MANGOHUD = "0";
    };
  };
  # The RTX 4080's DisplayPort audio: its profiles offer one port at a time,
  # so the PS VR2 (port 2, hw:1,7) never showed up next to the LG UltraFine
  # (port 1, hw:1,3). Pro Audio has all ports; named, the unused ones hidden.
  services.pipewire.wireplumber.extraConfig."60-rtx4080-displayport-audio"."monitor.alsa.rules" = [
    {
      matches = [ { "device.name" = "alsa_card.pci-0000_01_00.1"; } ];
      actions.update-props."device.profile" = "pro-audio";
    }
    {
      matches = [ { "node.name" = "alsa_output.pci-0000_01_00.1.pro-output-3"; } ];
      actions.update-props."node.description" = "LG UltraFine";
    }
    {
      matches = [ { "node.name" = "alsa_output.pci-0000_01_00.1.pro-output-7"; } ];
      actions.update-props."node.description" = "PS VR2";
    }
    {
      matches = [
        { "node.name" = "alsa_output.pci-0000_01_00.1.pro-output-8"; }
        { "node.name" = "alsa_output.pci-0000_01_00.1.pro-output-9"; }
      ];
      actions.update-props."node.disabled" = true;
    }
  ];
  # PS VR2 on Sony's PC adapter, on the RTX 4080's DisplayPort (modules/nixos/vr).
  modules.vr.enable = true;
  modules.vr.psvr2.enable = true; # drivers: driverkit (default), ignition, monado (psvr2-driver)
  modules.tailscale.enable = true;
  modules.tailscale.domain = "tailc4d4bc.ts.net"; # https://legion.tailc4d4bc.ts.net
  # Serves its store to the other machines and builds for them
  # (modules/common/nix-share.nix).
  modules.nix-share = {
    cache.enable = true;
    builder.serve = {
      enable = true;
      # /etc/nix/builder_ed25519.pub of each machine that builds here
      keys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIBfswYCvwpQpDJAmfZr62+/xEEnHtFN2qKfWzmqpA2V nix-builder@zephyrus"
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILX7028s3freLeAOGq9yeCBjK5vTwN+shRl+wzosdZoj nix-builder@macbook-pro"
      ];
    };
  };
  # The strongest machine goes first: /llm routes here while it's up.
  modules.local-ai = {
    enable = true;
    imageGen.enable = true;
    machines = [
      "legion"
      "zephyrus"
      "macbook-pro"
    ];
  };

  # Remote desktops for others on the GPU (modules/nixos/remote-desktop).
  # desktops.gnome.enable would add GNOME, but swaps dms-greeter for GDM.
  modules.remote-desktop = {
    enable = true;
    users = {
      mirza = {
        priority = 1000;
        tailscaleLogin = "mirzaesaaf@gmail.com";
      };
      maira.priority = 100;
    };
    guacamole.enable = true;
    # No gateway: clients only log in to it with NTLM, which needs a second,
    # plain-text password per user (see gateway.enable). Outside the tailnet,
    # the browser (guacamole) it is.
  };

  modules.silent-boot.enable = true;
  # Windows shares this ESP, so systemd-boot lists it on its own.
  boot.loader.systemd-boot.enable = true;
  # Show the boot menu long enough to pick Windows.
  boot.loader.timeout = 10;

  services.xserver.enable = true;
  modules.desktop.enable = true;
  modules.desktop.monitors = {
    lg-ultrafine = {
      match = {
        make = "LG Electronics";
        model = "LG ULTRAFINE";
      };
      settings = {
        width = 3840;
        height = 2160;
        refresh = "144.05";
        x = 0;
        y = 0;
        scale = 2;
      };
    };
    # No position yet: mango places it next to the others.
    tcl-tv = {
      match = {
        make = "TCL Corporation";
        model = "Beyond TV";
      };
      settings = {
        width = 3840;
        height = 2160;
        refresh = 60;
        scale = 2;
      };
    };
  };

  virtualisation.docker.enable = true;
  networking.nftables.enable = true;
  programs.virt-manager.enable = true;
  virtualisation.libvirtd.enable = true;
  virtualisation.incus.enable = true;
  virtualisation.incus.ui.enable = true;
  networking.firewall.trustedInterfaces = [ "incusbr0" ];
  virtualisation.spiceUSBRedirection.enable = true;

  # Previews of the blog's draft PRs, built by chronicle (users/mirza/linux.nix)
  # and served tailnet-only at https://legion.<tailnet>/blog-preview/.
  systemd.tmpfiles.rules = [ "d /var/lib/blog-preview 0755 mirza users -" ];
  modules.reverse-proxy.extraConfig = ''
    redir /blog-preview /blog-preview/
    handle_path /blog-preview/* {
      root * /var/lib/blog-preview
      try_files {path} {path}.html {path}/index.html
      file_server
    }
  '';

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
    };
  };

  # hs-fulda-vpn stays on zephyrus: one WireGuard address/key can't be up on
  # two machines at once.

  services.avahi.enable = true;
  services.avahi.publish.enable = null;
  services.avahi.publish.userServices = null;
  services.avahi.settings.publish = {
    disable-publishing = false;
    publish-addresses = true;
    disable-user-service-publishing = false;
  };
}
