# Shared home-manager config for every platform. Platform-specific bits live
# in ./linux.nix and ./darwin.nix (each a no-op on the other platform).
# Dotfiles live in ./.config; each layer lists the folders it links.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
{
  imports = [
    ./linux.nix
    ./darwin.nix
    inputs.chronicle.homeManagerModules.default
    inputs.agentsync.homeManagerModules.default
  ];

  # Home Manager release of the first activation; don't bump without reading
  # the Home Manager release notes.
  home.stateVersion = "26.11";

  modules.defaults.enable = true;
  modules.kubernetes.enable = true;
  modules.vpn.enable = true;
  modules.shell.enable = true; # zsh, tmux, neovim, direnv, fzf, starship

  programs.home-manager.enable = true;
  programs.claude-code = {
    enable = true;
    # Merged over ~/.claude/settings.json on every switch, so only fixed
    # preferences go here; /model, /effort etc. save to that file, which
    # home-sync carries to the other machines.
    # No Co-Authored-By trailer or PR footer.
    settings.attribution = {
      commit = "";
      pr = "";
    };
  };

  # Go's workspace (installed tools, module cache) out of sight instead of
  # ~/go. The go package itself comes from modules.giantswarm.
  programs.go = {
    enable = true;
    package = null;
    env.GOPATH = "${config.xdg.dataHome}/go";
  };
  home.sessionPath = [ "${config.xdg.dataHome}/go/bin" ];
  programs.toolsets.enable = true; # `tools use <toolset>...` (./toolsets)
  # `profile claude local|cloud`, opencode, Matt Pocock's skills
  # (modules/home-manager/local-ai).
  modules.local-ai-client.enable = true;
  # chronicle CLI, MCP server and skill in every agent; the collector itself
  # runs on legion only (linux.nix). Answer its questions with `chronicle
  # nudges` or by asking any agent.
  programs.chronicle.enable = true;

  programs.antigravity-cli = {
    enable = true;
    # Merge MCP config into writable ~/.gemini/config/mcp_config.json (like
    # programs.claude-code does for ~/.claude/settings.json).
    mutableSettings = true;
    # By name, not store path: ~/.gemini is synced between Linux and macOS
    # (home-sync), whose store paths differ.
    mcpServers.chronicle.command = lib.mkForce "chronicle";
  };

  # agentsync CLI and shell completions on every machine; the background
  # daemon runs on legion only (linux.nix). Hooks stay off because native
  # sync + the legion daemon handle everything (and stop hooks on other
  # machines would sync without legion's config/state).
  programs.agentsync = {
    enable = true;
    hooks.enable = false;
  };

  # Folders synced between the machines over the tailnet
  # (modules/home-manager/home-sync.nix); the rest of ~ stays per machine.
  # Sync another folder: add it here (hostPaths/hosts for per-host paths).
  # One-off copy of anything under ~: `home-sync push PATH [-t HOST]`.
  modules.home-sync = {
    enable = true;
    # `syncthing device-id` on each machine.
    devices = {
      legion = "53K6PDQ-2LS5K3P-F5CRUBU-DDKRQLX-AWSYUPU-GMFNQLP-HDKWTPC-TWWYGA3";
      zephyrus = "KISVEKP-LYY6NDI-YMM366Y-KA3DMTB-K6MXXBW-VPPOSNX-RQOTLZN-JDIXRAP";
      macbook-pro = "66XACGN-E62CAJN-QU5I76G-ZDBCPMU-OUHKYBL-XQ5ZYOX-O6CGOYW-2KL2OQX";
    };
    folders = {
      src.path = "src";
      dotfiles.path = ".dotfiles"; # uncommitted work follows you
      documents.path = "Documents";

      # Sessions (projects/), memory, history, plugins and settings sync, so
      # `claude --resume` picks up a session from the other machine.
      claude = {
        path = ".claude";
        ignores = [
          "/.credentials.json" # OAuth tokens rotate: log in on each machine
          "/backups" # of ~/.claude.json, which is rewritten by every instance
          "/profile.json" # profile-switch link into this host's store
          "/sessions" # live session PIDs
          "/session-env"
          "/shell-snapshots"
          "/ide"
          "/daemon*"
          "/jobs"
          "/cache"
          "/paste-cache"
          "/telemetry"
          "/policy-limits*" # fetched and signed per machine
          "/remote-settings*"
          "/.last-cleanup"
        ];
      };

      # Antigravity's conversations, brain and settings; its live database
      # and daemon state stay per machine.
      antigravity = {
        path = ".gemini";
        ignores = [
          "/antigravity-cli/conversation_summaries.db*"
          "/antigravity-cli/jetski_state.pbtxt"
          "/antigravity-cli/installation_id"
          "/antigravity-cli/daemon"
          "/antigravity-cli/presence"
          "/antigravity-cli/persistent_terminals"
          "/antigravity-cli/cache"
          "/antigravity-cli/bin"
          "/antigravity-cli/builtin"
          "/antigravity-cli/log"
          "/antigravity-cli/crashes"
          "/antigravity-cli/cli.log"
        ];
      };
    };
    # Gitignored, but local work, secrets or state wanted on every machine.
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
  programs.zsh.enable = true;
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

  # SSH agent: one stable socket (~/.ssh/agent.sock) for every shell and GUI
  # app, linked to the chosen agent with `profile ssh <agent>`;
  # `profile ssh <agent> -- ssh host` uses another agent for one command.
  programs.profile-switch = {
    enable = true;
    switches.ssh = {
      link = "${config.home.homeDirectory}/.ssh/agent.sock";
      default = "bitwarden";
      env = "SSH_AUTH_SOCK";
      kind = "socket";
      session = true;
      options.bitwarden = "${config.home.homeDirectory}/.bitwarden-ssh-agent.sock";
      # Plain OpenSSH agent (systemd on Linux, launchd on macOS). Expanded at
      # runtime: the socket lives in a per-user temp dir.
      options.local =
        if pkgs.stdenv.hostPlatform.isDarwin then
          "$(${lib.getExe pkgs.getconf} DARWIN_USER_TEMP_DIR)/${config.services.ssh-agent.socket}"
        else
          "$XDG_RUNTIME_DIR/${config.services.ssh-agent.socket}";
    };
  };
  services.ssh-agent.enable = true;

  programs.firefox.enable = true;
  programs.lapce.enable = true;
  programs.zed-editor = {
    enable = true;
    # Settings: .config/zed/settings.json (linked below, writable). Nix language
    # server and formatter on Zed's PATH on every platform.
    extraPackages = with pkgs; [
      nixd
      nixfmt
    ];
    # By name, not store path: the settings file is in this repo, synced
    # between platforms whose store paths differ (home-sync).
    userSettings.context_servers.chronicle.command = lib.mkForce "chronicle";
  };

  programs.obsidian = {
    enable = true;
    defaultSettings.corePlugins = [
      "audio-recorder"
      "backlink"
      "bookmarks"
      "canvas"
      "command-palette"
      "daily-notes"
      "editor-status"
      "file-explorer"
      "file-recovery"
      "global-search"
      "graph"
      "markdown-importer"
      "note-composer"
      "outgoing-link"
      "outline"
      "page-preview"
      "properties"
      # "publish"
      "random-note"
      "slash-command"
      "slides"
      "switcher"
      # "sync"
      "tag-pane"
      "templates"
      "word-count"
      "workspaces"
      "zk-prefixer"
    ];
    defaultSettings.communityPlugins = with pkgs.obsidian-plugins; [
      github-embeds
      shiki
    ];

    vaults.tinkering = {
      enable = true;
      target = "src/personal/tinkering/content";
    };
  };
  # Obsidian's config dir has to exist before the vault module writes to it.
  home.activation.createObsidianDir = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run mkdir -p "${
      if pkgs.stdenv.hostPlatform.isDarwin then
        "${config.home.homeDirectory}/Library/Application Support"
      else
        config.xdg.configHome
    }/obsidian"
  '';

  # Bitwarden's data.json mixes UI settings with the encrypted vault/tokens,
  # so keep it local and merge only our non-secret SSH agent settings in place.
  home.activation.bitwardenSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if [[ ! -v DRY_RUN ]]; then
      bw_file="${
        if pkgs.stdenv.hostPlatform.isDarwin then
          "${config.home.homeDirectory}/Library/Application Support"
        else
          config.xdg.configHome
      }/Bitwarden/data.json"
      mkdir -p "$(dirname "$bw_file")"
      if [ ! -s "$bw_file" ]; then
        printf '{}\n' > "$bw_file"
        chmod 0600 "$bw_file"
      fi
      (
        bw_tmp="$(mktemp "$(dirname "$bw_file")/.data.json.XXXXXX")"
        trap 'rm -f "$bw_tmp"' EXIT
        chmod 0600 "$bw_tmp"
        ${lib.getExe pkgs.jq} '
          .global_desktopSettings_sshAgentEnabled = true
          | reduce ((.global_account_accounts // {}) | keys[]) as $id (.;
              .["user_\($id)_desktopSettings_sshAgentRememberAuthorizations"] = "rememberUntilLock"
            )
        ' "$bw_file" > "$bw_tmp"
        if ! cmp -s "$bw_tmp" "$bw_file"; then
          mv -f "$bw_tmp" "$bw_file"
        fi
      )
    fi
  '';

  home.packages = with pkgs; [
    wget
    curl
    # `deploy .#<host>`: switch machines (flake.nix deploy.nodes). Flakes
    # evaluate purely, so the nodes can't name the user running it: the
    # wrapper passes it as --ssh-user (which the home profile activates as)
    # unless one is given.
    (writeShellScriptBin "deploy" ''
      for arg in "$@"; do
        case $arg in --ssh-user | --ssh-user=*) exec ${deploy-rs}/bin/deploy "$@" ;; esac
      done
      exec ${deploy-rs}/bin/deploy --ssh-user "$(id -un)" "$@"
    '')

    rclone
    catppuccin

    # Graphical applications
    discord
    google-chrome
    mailspring
    kitty
    slack
    postman
    bitwarden-desktop
    bitwarden-cli
    lite-xl
    thincast-client # RDP client for legion's remote desktops (pkgs/thincast-client.nix)

    # Language toolchains (GHC, node, python, JDK, ...) live in per-project
    # devenv shells: `nix flake init -t ~/.dotfiles` for a new project.

    # Utilities
    cachix
    cachix-sync # pushes what this machine built to the mirza cache
    gh
    bleachbit
    czkawka-full
    moodle-dl

    # (azure-cli.withExtensions [ azure-cli.extensions.ssh ])
    ansible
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
      # met3d is Linux-only
      home.packages = lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.met3d ];
    };

    work.configuration = {
      xdg.dataFile."home-manager/profile".text = "work";
      modules.giantswarm.enable = true;
      programs.git.settings.user.email = lib.mkForce "mirza@giantswarm.io";
    };
  };
}
