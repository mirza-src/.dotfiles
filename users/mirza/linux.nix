# Linux-only home-manager config. The desktop itself (mango + DMS) comes from
# the host; its per-user half is modules/home-manager/desktop.nix, on by
# default (modules.desktop.useDefault).
{
  config,
  lib,
  pkgs,
  ...
}:
lib.mkIf pkgs.stdenv.hostPlatform.isLinux {

  home.packages = with pkgs; [
    i2c-tools
    gcr_4 # GNOME keyring prompts (gcr-prompter)

    # Graphical applications (macOS equivalents in darwin.nix)
    libreoffice
    vlc
    ghostty
    veracrypt
    protonplus
    rocketchat-desktop
    kdePackages.dolphin
    kdePackages.ark
    kdePackages.filelight # disk usage (sunburst)
  ];

  # ~/Documents, ~/Downloads, ~/Pictures, ... (user-dirs.dirs), created when
  # missing, e.g. on a fresh install.
  xdg.userDirs = {
    enable = true;
    createDirectories = true;
  };

  # Linux-only app configs from ./.config (writable symlinks into this repo).
  xdg.configFile = config.lib.dotfiles.linkDirs [
    ./.config/dms
    ./.config/mango
  ];

  # My games on every machine (modules/home-manager/games.nix), on top of the
  # machine's own list; shared with Windows unless library = "local".
  modules.games = {
    enable = true;
    onSteamRunning = "restart";
  };
  programs.steam.config.apps = {
    # "1091500".name = "Cyberpunk 2077";
  };

  # ~ synced between the two NixOS machines (modules/home-manager/home-sync.nix).
  # Device IDs: `syncthing device-id` on each machine.
  # chronicle's collector owns the session archive and effort notes; it
  # runs on legion only. Settings: chronicle's internal/config/config.go.
  programs.chronicle = {
    collector = {
      enable = true;
      host = "legion";
    };
    settings = {
      # 0: ask before drafting each finished effort; raise to auto-draft.
      maxOpenDrafts = 0;
      # Draft PR previews, served by Caddy on legion (hosts/nixos/legion).
      previewDir = "/var/lib/blog-preview";
      previewURL = "https://legion.tailc4d4bc.ts.net/blog-preview";
      denylist = [ ];
    };
  };

  modules.home-sync = {
    enable = true;
    devices = {
      legion = "53K6PDQ-2LS5K3P-F5CRUBU-DDKRQLX-AWSYUPU-GMFNQLP-HDKWTPC-TWWYGA3";
      zephyrus = "KISVEKP-LYY6NDI-YMM366Y-KA3DMTB-K6MXXBW-VPPOSNX-RQOTLZN-JDIXRAP";
    };
    # Gitignored, but local work, secrets or state wanted on both machines.
    alwaysSync = [
      ".claude/settings.local.json"
      ".env"
      ".env.*"
      "*.tfstate"
      "*.tfstate.backup"
      "*.tfvars"
      # flatcar/scripts keeps its agent plans out of git (.git/info/exclude)
      "/src/giantswarm/flatcar/scripts/docs/agents"
      "/src/giantswarm/flatcar/scripts/GLOSSARY.md"
    ];
  };
}
