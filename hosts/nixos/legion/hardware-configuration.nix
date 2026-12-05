# Written by hand for the 4TB disk, partitioned and installed from zephyrus
# (whose generated config would describe the laptop): 4GB ESP first, then
# btrfs with @, @home and a nested /swap subvolume. Regenerate on the PC with
# `nixos-generate-config --show-hardware-config` to pick up its exact modules,
# keeping the fileSystems below.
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
    device = "/dev/disk/by-uuid/0b6fb315-7bb0-4d45-8283-87633dcb0a75";
    fsType = "btrfs";
    options = [
      "subvol=@"
      "compress=zstd:1" # filesystem-wide (incl. @home, @shared), set by the first mount
    ];
  };

  fileSystems."/home" = {
    device = "/dev/disk/by-uuid/0b6fb315-7bb0-4d45-8283-87633dcb0a75";
    fsType = "btrfs";
    options = [
      "subvol=@home"
      "compress=zstd:1"
    ];
  };

  fileSystems."/boot" = {
    device = "/dev/disk/by-uuid/331D-6C69";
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
