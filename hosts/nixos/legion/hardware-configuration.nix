# Written by hand before the 4TB disk moved over from zephyrus (same
# filesystems). Regenerate on the PC with `nixos-generate-config --show-hardware-config`
# and keep the fileSystems below unless the disk layout changed.
{
  config,
  lib,
  modulesPath,
  ...
}:

{
  imports = [
    (modulesPath + "/installer/scan/not-detected.nix")
  ];

  boot.initrd.availableKernelModules = [
    "nvme"
    "xhci_pci"
    "ahci"
    "usbhid"
    "usb_storage"
    "sd_mod"
  ];
  boot.initrd.kernelModules = [ ];
  boot.kernelModules = [ "kvm-intel" ];
  boot.extraModulePackages = [ ];

  fileSystems."/" = {
    device = "/dev/disk/by-uuid/10d0fa4d-145c-42d5-99eb-58b736fbd6dd";
    fsType = "btrfs";
    options = [ "subvol=@" ];
  };

  fileSystems."/home" = {
    device = "/dev/disk/by-uuid/10d0fa4d-145c-42d5-99eb-58b736fbd6dd";
    fsType = "btrfs";
    options = [ "subvol=@home" ];
  };

  # TODO: switch to the new 4GB ESP once it exists (migration step 6).
  fileSystems."/boot" = {
    device = "/dev/disk/by-uuid/6EA9-5E67";
    fsType = "vfat";
    options = [
      "fmask=0077"
      "dmask=0077"
    ];
  };

  swapDevices = [ ];

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
  hardware.cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;
}
