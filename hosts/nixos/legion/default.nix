# Lenovo Legion Tower 7i: i7-13700KF (no iGPU), RTX 4080, 64 GB.
# NixOS on the 2TB Samsung PM9A1 (managed by disko), Windows on the 4TB Fanxiang.
{
  config,
  lib,
  pkgs,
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

  services.desktop = {
    enable = true;
    # Isolated MangoWM session for the TCL TV on HDMI-A-1, controlled via OpenHID.
    # Switch `backend` between "nested" (default) and "drm-lease".
    tvSession = {
      enable = true;
      backend = "drm-lease";
      monitor = {
        name = "tcl-tv";
        connector = "HDMI-A-1";
      };
      audioSink = "alsa_output.pci-0000_01_00.1.hdmi-stereo";
      bluetoothHid = {
        enable = true;
        devices = [
          {
            name = "OnePlus 15R";
            uniq = "78:ed:bc:5e:82:98";
          }
        ];
      };
    };
  };
  virtualisation.workstation.enable = true;
  programs.met3d = {
    enable = true;
    sharedDir = "/mnt/shared/met3d";
  };

  # Windows on the 4TB Fanxiang NVMe (modules/nixos/storage/windows.nix): mount privately
  # and bind-mount C:\Shared to /mnt/shared so Windows system dirs stay hidden.
  # ntfs3 gives the whole disk (and its binds) one mode, so the disk sits in a
  # root-only directory instead: users can't reach it, /mnt/shared bypasses it.
  # ~/Shared links to it for every user (file managers don't list bind mounts).
  # Everyone edits everything in /mnt/shared: bindfs makes it group users,
  # group read-write. Games/ is a plain bind over it so Steam skips FUSE; there
  # the umask below keeps what Steam writes group-writable.
  systemd.tmpfiles.rules = [
    "d /mnt/.windows 0700 root root -"
  ]
  ++ lib.concatMap (user: [
    "L ${user.home}/Shared - - - - /mnt/shared"
  ]) (lib.attrValues (lib.filterAttrs (_: user: user.isNormalUser) config.users.users));
  storage.windows.mounts.ntfs.windows = {
    device = "/dev/disk/by-uuid/1A0AB3AA0AB380F5";
    mountPoint = "/mnt/.windows/disk";
    binds."/mnt/shared" = {
      subpath = "Shared";
      groupWritable = true;
    };
    binds."/mnt/shared/Games" = "Shared/Games";
  };
  # Group-writable new files in every login session (all users share the
  # primary group users; homes stay private at 0700).
  security.pam.services =
    lib.genAttrs
      [
        "login"
        "greetd"
        "sshd"
        "xrdp-sesman"
        "systemd-user"
      ]
      (_: {
        rules.session.umask = {
          control = "optional";
          modulePath = "${pkgs.pam}/lib/security/pam_umask.so";
          args = [ "umask=0002" ];
          order = 10050;
        };
      });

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
  # Tailnet AI hub: local-balanced (RTX 4080 + 64GB RAM MoE offload) + LiteLLM (:4000) + Whisper STT (/whisper).
  services.local-ai = {
    enable = true;
    role = "coder";
    hub.enable = true;
    stt.enable = true;
  };

  # Always-on Hermes Agent gateway + Webapp + OpenAI API server behind Caddy.
  services.hermes-hub.enable = true;

  # Remote desktops for others on the GPU (modules/nixos/desktop/remote-desktop).
  services.remote-desktop = {
    enable = true;
    users = {
      mirza = {
        priority = 1000;
        tailscaleLogin = "mirzaesaaf@gmail.com";
      };
      maira = { };
      nirj = { };
      nhi = { };
    };
    guacamole.enable = true;
  };

  # Previews of the blog's draft PRs, built by chronicle (users/mirza/linux.nix)
  # and served tailnet-only at https://legion.<tailnet>/blog-preview/.
  systemd.tmpfiles.settings.blog-preview."/var/lib/blog-preview".d = {
    mode = "0755";
    user = "mirza";
    group = "users";
  };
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
