{ lib, config, ... }:
{
  programs.dms-greeter.configHome = "/home/mirza";
  # The greeter runs its own mango (as the greeter user, without ~/.config/mango);
  # this is its config. Same monitor as mirza's (dms/outputs.conf).
  programs.dms-greeter.compositor.customConfig =
    lib.mkIf (config.programs.dms-greeter.compositor.name == "mango")
      ''
        cursor_size=24
        cursor_theme=Adwaita
        monitor_rule=name:^DP-1$,width:3840,height:2160,refresh:144.05,x:0,y:0,scale:2,rr:0,vrr:0
      '';

  users.users.mirza = {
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

  # Her home came along on the 4TB disk from zephyrus.
  users.users.maira = {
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
}
