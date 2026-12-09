# Lenovo Legion Tower 7i: i7-13700KF (no iGPU), RTX 4080, 64 GB.
# NixOS on the 2TB Samsung PM9A1 (managed by disko), Windows on the 4TB Fanxiang.
{
  inputs,
  ...
}:
{
  imports = [
    ./sunshine.nix

    inputs.disko.nixosModules.disko
    ./disko.nix
    ./hardware-configuration.nix

    inputs.nixos-hardware.nixosModules.common-pc
    inputs.nixos-hardware.nixosModules.common-pc-ssd
    inputs.nixos-hardware.nixosModules.common-cpu-intel-cpu-only
  ];

  # The disk was installed as zephyrus with 26.11; don't bump.
  system.stateVersion = "26.11";

  boot.kernelParams = [ "kvm.enable_virt_at_load=0" ];
  boot.silent.enable = true;
  # Windows shares this ESP, so systemd-boot lists it on its own.
  boot.loader.systemd-boot.enable = true;
  # Show the boot menu long enough to pick Windows.
  boot.loader.timeout = 10;

  host = {
    enable = true;
    primaryUser = "mirza";
    displayName = "Legion Tower 7i";
  };
  programs.shell.enable = true;
  programs.workstation.enable = true;
  programs.dev.enable = true;
  programs.onepassword.enable = true;

  hardware.audio.enable = true;
  hardware.bluetooth.enable = true;
  hardware.gpu.nvidia.enable = true;
  # legion-lights toggle; sleeps in s2idle while lit (modules/nixos/hardware/legion-lights.nix)
  hardware.legion-lights = {
    enable = true;
    sleepWithLights = true;
  };

  services.desktop.enable = true;
  virtualisation.workstation.enable = true;

  # Windows on the 4TB Fanxiang NVMe (modules/nixos/storage/windows.nix): mount privately
  # and bind-mount C:\Shared to /mnt/shared so Windows system dirs stay hidden.
  storage.windows.mounts.ntfs.windows = {
    device = "/dev/disk/by-uuid/1A0AB3AA0AB380F5";
    mountPoint = "/mnt/.windows";
    binds."/mnt/shared" = "Shared";
  };

  programs.gaming.enable = true;
  programs.games = {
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

  # PS VR2 on Sony's PC adapter, on the RTX 4080's DisplayPort (modules/nixos/gaming/vr).
  programs.vr.enable = true;
  programs.vr.psvr2.enable = true; # drivers: driverkit (default), ignition, monado (psvr2-driver)

  services.tailscale.enable = true; # https://legion.tailc4d4bc.ts.net
  # Serves its store to the other machines and builds for them
  # (modules/common/services/nix-share.nix).
  services.nix-share = {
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
  services.local-ai = {
    enable = true;
    imageGen.enable = true;
  };

  # Remote desktops for others on the GPU (modules/nixos/desktop/remote-desktop).
  services.remote-desktop = {
    enable = true;
    users = {
      mirza = {
        priority = 1000;
        tailscaleLogin = "mirzaesaaf@gmail.com";
      };
      maira.priority = 100;
    };
    guacamole.enable = true;
  };

  # Previews of the blog's draft PRs, built by chronicle (users/mirza/linux.nix)
  # and served tailnet-only at https://legion.<tailnet>/blog-preview/.
  systemd.tmpfiles.rules = [ "d /var/lib/blog-preview 0755 mirza users -" ];
  services.reverse-proxy.extraConfig = ''
    redir /blog-preview /blog-preview/
    handle_path /blog-preview/* {
      root * /var/lib/blog-preview
      try_files {path} {path}.html {path}/index.html
      file_server
    }
  '';

  # hs-fulda-vpn stays on zephyrus: one WireGuard address/key can't be up on
  # two machines at once.
}
