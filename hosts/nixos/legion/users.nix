_: {
  programs.dms-greeter.configHome = "/home/mirza";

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
