# Shared NixOS user accounts across hosts.
{
  lib,
  config,
  ...
}:
let
  cfg = config.host;
in
{
  options.host.users.enable = lib.mkEnableOption "shared household users (mirza, maira)" // {
    default = true;
  };

  config = lib.mkIf (cfg.enable && cfg.users.enable) {
    programs.dms-greeter.configHome = lib.mkDefault "/home/${cfg.primaryUser}";

    users.users = {
      mirza = {
        isNormalUser = true;
        description = "Mirza Esaaf Shuja";
        uid = 1000; # pinned: files copied between disks keep their owner
        autoSubUidGidRange = true;
        initialPassword = "password"; # Change this on first login
        extraGroups = [
          "networkmanager"
          "wheel"
          "docker"
          "podman"
          "input"
          "audio"
          "video"
          "incus-admin"
          "libvirtd"
        ];
      };

      maira = {
        isNormalUser = true;
        description = "Maira Tariq";
        uid = 1001;
        autoSubUidGidRange = true;
        initialPassword = "password"; # Change this on first login
        extraGroups = [
          "networkmanager"
          "docker"
          "podman"
          "input"
          "audio"
          "video"
        ];
      };
    };
  };
}
