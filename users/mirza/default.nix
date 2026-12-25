# Shared home-manager config for every platform. Platform-specific bits live
# in ./linux.nix and ./darwin.nix (each a no-op on the other platform).
# Dotfiles live in ./.config; each layer lists the folders it links.
{
  config,
  lib,
  pkgs,
  ...
}:
{
  imports = [
    ./linux.nix
    ./darwin.nix
  ];

  # Home Manager release of the first activation; don't bump without reading
  # the Home Manager release notes.
  home.stateVersion = "26.11";

  home.defaults.enable = true;
  programs.shell.enable = true; # zsh, tmux, neovim, direnv, fzf, starship, GOPATH
  programs.deploy.enable = true; # deploy wrapper, cachix, cachix-sync
  programs.bitwarden.enable = true; # Bitwarden desktop + CLI, SSH agent switch
  programs.local-ai.enable = true; # opencode, claude (work), antigravity, chronicle, agentsync
  programs.ai-agents.enable = true; # hermes-agent CLI, shared persona links
  programs.kubernetes.enable = true;
  programs.vpn.enable = true;
  programs.toolsets.enable = true; # `tools use <toolset>...`
  services.hermes-ssh.enable = false; # machine-to-machine SSH for Hermes
  services.home-sync.enable = false; # disabled while revisiting Syncthing ignores

  programs.git = {
    enable = true;
    signing.signByDefault = true;
    signing.format = "ssh";
    ignores = [ "**/.claude/settings.local.json" ];
    settings = {
      gpg.ssh.defaultKeyCommand = "ssh-add -L";
      user.name = "Mirza Esaaf Shuja";
      user.email = "mirzaesaaf@gmail.com";
      core.filemode = false;
      push.autoSetupRemote = true;
    };
  };

  programs.zed-editor = {
    enable = true;
    # Binary comes from the host (programs.workstation); HM only writes user settings.
    package = null;
    # By name, not store path: the settings file is in this repo, synced
    # between platforms whose store paths differ (home-sync).
    userSettings.context_servers.chronicle.command = lib.mkForce "chronicle";
  };

  programs.obsidian = {
    enable = true;
    vaults.tinkering = {
      enable = true;
      target = "src/personal/tinkering/content";
    };
  };

  home.packages = with pkgs; [
    discord
    slack
    postman
    thincast-client # RDP client for legion's remote desktops (pkgs/thincast-client.nix)
    bleachbit
  ];

  # Cross-platform app configs from ./.config (writable symlinks into this repo).
  xdg.configFile = config.lib.dotfiles.linkDirs [
    ./.config/ghostty
    ./.config/kitty
    ./.config/zed
  ];

  # Each specialisation writes its name to ~/.local/share/home-manager/profile,
  # shown at the start of the starship prompt (custom.hm_profile). The base
  # home has no such file, so nothing is shown there.
  specialisation = {
    study.configuration = {
      xdg.dataFile."home-manager/profile".text = "study";
      home.packages = [ pkgs.moodle-dl ];
    };

    work.configuration = {
      xdg.dataFile."home-manager/profile".text = "work";
      programs.giantswarm.enable = true;
      programs.git.settings.user.email = lib.mkForce "mirza@giantswarm.io";
    };
  };
}
