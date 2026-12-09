# Container and VM workstation stack (Docker, libvirt/virt-manager, Incus).
{
  lib,
  config,
  ...
}:
let
  cfg = config.virtualisation.workstation;
in
{
  options.virtualisation.workstation.enable = lib.mkEnableOption "Docker, libvirt/virt-manager, Incus, and SPICE USB redirection";

  config = lib.mkIf cfg.enable {
    virtualisation.docker.enable = true;
    networking.nftables.enable = true;
    programs.virt-manager.enable = true;
    virtualisation.libvirtd.enable = true;
    virtualisation.incus.enable = true;
    virtualisation.incus.ui.enable = true;
    networking.firewall.trustedInterfaces = [ "incusbr0" ];
    virtualisation.spiceUSBRedirection.enable = true;
  };
}
