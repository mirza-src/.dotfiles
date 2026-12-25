{
  lib,
  config,
  inputs,
  ...
}:
{
  imports = [
    ./hardware-configuration.nix

    inputs.nixos-hardware.nixosModules.common-pc-laptop-ssd
    inputs.nixos-hardware.nixosModules.common-cpu-amd
    inputs.nixos-hardware.nixosModules.common-cpu-amd-pstate
    inputs.nixos-hardware.nixosModules.common-gpu-amd
    inputs.nixos-hardware.nixosModules.common-gpu-nvidia
  ];

  # NixOS release of the first install; don't bump (see `man configuration.nix`).
  system.stateVersion = "26.11";

  boot.kernelParams = [
    "kvm.enable_virt_at_load=0"
    "nvme_core.default_ps_max_latency_us=0"
    # The kernel refuses to hibernate while any process holds memfd_secret
    # memory, and Bitwarden desktop always does. Off = it falls back to
    # ordinary locked memory.
    "secretmem.enable=0"
    # LZ4 instead of the default LZO for the hibernation image: quicker to
    # read back on resume.
    "hibernate.compressor=lz4"
  ];
  boot.silent.enable = true;
  # boot.secureBoot.enable = true;
  boot.loader.systemd-boot.enable = true;

  # Swap file for hibernation (32 GB RAM). NixOS creates it on activation,
  # with CoW disabled as btrfs requires.
  swapDevices = [
    {
      device = "/swap/swapfile";
      size = 40 * 1024; # MiB
    }
  ];

  # Power off the ordinary way after writing the hibernation image instead
  # of through the firmware's S4 path, which intermittently leaves this
  # laptop switched on. Needs patches/nvidia-open-hibernate-shutdown-deadlock.patch.
  systemd.sleep.settings.Sleep.HibernateMode = "shutdown";
  systemd.sleep.settings.Sleep.HibernateDelaySec = "1h";

  # Keep amdgpu out of the initrd (nixos-hardware's common-gpu-amd puts it
  # there); resuming from hibernation hangs or kills the iGPU with it in stage 1.
  hardware.amdgpu.initrd.enable = false;

  # Debugging freezes after resume (dGPU falling off the bus, 2026-11-16).
  boot.kernel.sysctl."kernel.hung_task_warnings" = -1;

  networking.networkmanager.wifi.powersave = false; # see WIFI_PWR_ON_BAT in power.nix

  host = {
    enable = true;
    primaryUser = "mirza";
    displayName = "Zephyrus G14";
  };
  programs.shell.enable = true;
  programs.workstation.enable = true;
  programs.dev.enable = true;
  programs.onepassword.enable = true;
  programs.met3d.enable = true;

  hardware.audio.enable = true;
  hardware.bluetooth.enable = true;
  hardware.asus.enable = true;
  hardware.power.enable = true;
  hardware.gpu.nvidia.enable = true;
  hardware.gpu.nvidia-prime = {
    enable = true;
    amdBusId = "PCI:101:0:0";
    nvidiaBusId = "PCI:100:0:0";
  };
  # Experimental: live panel switching between iGPU and dGPU (cardwire
  # "ultimate" mode), see modules/nixos/hardware/gpu/dynamic-mux.nix.
  hardware.gpu.dynamic-mux.enable = true;

  programs.gaming.enable = true;
  programs.vr.enable = true;
  programs.vr.psvr2.enable = true; # drivers: driverkit (default), ignition, monado (psvr2-driver)

  services.desktop.enable = true;
  services.desktop.dms.settings.batteryChargeLimit = 80;
  services.desktop.dms.pluginSettings.rogControl.chassis = "Platinum White";
  services.desktop.monitors = {
    # eDP-1 on the iGPU, eDP-2 on the dGPU: matched by make/model instead.
    internal = {
      match = {
        make = "Samsung Display Corp.";
        model = "ATNA40CU05-0";
      };
      settings = {
        width = 2880;
        height = 1800;
        refresh = "60.001";
        x = 0;
        y = 0;
        scale = 2;
      };
    };
    # Left of the laptop.
    lg-ultrafine.settings.x = -1920;
  };
  programs.dms-greeter.compositor.customConfig =
    lib.mkIf (config.programs.dms-greeter.compositor.name == "mango")
      ''
        cursor_size=24
        cursor_theme=Adwaita
        trackpad_natural_scrolling=1
        monitor_rule=name:^eDP-1$,width:2880,height:1800,refresh:60,x:0,y:0,scale:2,rr:0,vrr:0
        monitor_rule=name:^eDP-2$,width:2880,height:1800,refresh:60,x:0,y:0,scale:2,rr:0,vrr:0
      '';

  # Face authentication (Gaze): sudo, polkit and the DMS lock screen.
  services.face-auth = {
    enable = true;
    irCamera = "usb:3277:0060";
    greeter = true; # dms-greeter face login + gnome-keyring unlock (run `gaze keyring` once)
  };

  virtualisation.workstation.enable = true;

  services.tailscale.enable = true; # https://zephyrus.tailc4d4bc.ts.net
  services.nix-share = {
    cache.enable = true;
    builder.hosts.legion = { };
  };
  # Tailnet local-fast / classifier node (RTX 5070 Ti 12GB).
  services.local-ai = {
    enable = true;
    role = "fast";
    stt = {
      enable = true;
      modelFile = "ggml-base.bin";
      useGpu = false; # keep all 12 GB VRAM free for Qwen3.5-9B + KV cache
    };
  };

  # Hermes Agent gateway on zephyrus (accessible at https://zephyrus.<tailnet>/hermes).
  services.hermes-hub.enable = true;

  networking.vpn.hs-fulda = {
    enable = true;
    address = [
      "10.248.0.9/19"
      "2001:638:301:f820::9/64"
    ];
  };
}
