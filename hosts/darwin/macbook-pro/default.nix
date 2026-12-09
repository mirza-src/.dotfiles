# MacBook Pro (14", M1 Pro, 2021), nix-darwin with Lix.
#
# First-time setup:
#   1. Install Lix:
#        curl -sSf -L https://install.lix.systems/lix | sh -s -- install
#   2. Clone this repo to ~/.dotfiles (git comes with nix shell if the Xcode
#      command line tools aren't installed):
#        nix shell nixpkgs#git -c git clone <repo> ~/.dotfiles
#   3. Let nix-darwin take over the files the installer created:
#        sudo mv /etc/nix/nix.conf /etc/nix/nix.conf.before-nix-darwin
#      (nix-darwin names any other file it refuses to overwrite, e.g.
#      /etc/zshrc; move those aside the same way.)
#   4. First switch (sets the hostname, so later switches find this config):
#        sudo nix --extra-experimental-features 'nix-command flakes' \
#          run nix-darwin#darwin-rebuild -- switch --flake ~/.dotfiles#macbook-pro
#   5. Home: nh home switch (and from then on: nh darwin switch).
{
  nixpkgs.hostPlatform = "aarch64-darwin";

  # nix-darwin release of the first install; see `darwin-rebuild changelog`
  # before changing.
  system.stateVersion = 7;

  host = {
    enable = true;
    primaryUser = "mirza";
    displayName = "MacBook Pro M1";
  };
  programs.shell.enable = true;
  programs.workstation.enable = true;
  programs.dev.enable = true;
  programs.onepassword.enable = true;
  services.keep-awake.enable = true;
  services.tailscale.enable = true;
  services.tailscale.tailnetDomain = "tailc4d4bc.ts.net"; # https://macbook-pro.tailc4d4bc.ts.net
  # Remote Login, key-only (keys: users/mirza/authorized_keys), like the
  # NixOS hosts; deploy-rs reaches the Mac through it. Its home-manager copies
  # apps, which macOS only allows over SSH with Full Disk Access (not
  # settable from Nix): System Settings > General > Sharing > Remote Login
  # (i) > "Allow full disk access for remote users".
  services.openssh = {
    enable = true;
    extraConfig = ''
      PasswordAuthentication no
      KbdInteractiveAuthentication no
      PermitRootLogin no
    '';
  };
  # Shares its store with the other machines; x86_64-linux builds go to
  # legion (modules/common/nix-share.nix).
  services.nix-share = {
    cache.enable = true;
    builder.hosts.legion = { };
  };
  # http://macbook-pro/ (Open WebUI), /llm (local models on whichever
  # machine is free), /comfyui/; see modules/common/local-ai.nix.
  services.local-ai = {
    enable = true;
    imageGen.enable = true;
    machines = [
      "legion"
      "zephyrus"
      "macbook-pro"
    ];
  };

  networking.vpn.hs-fulda = {
    enable = true;
    address = [
      "10.248.0.136/19"
      "2001:638:301:f820::88/64"
    ];
    mtu = 1392;
  };
}
