# Keeps ~ in sync between machines with Syncthing, peer to peer over the
# tailnet only: no global discovery, no relays, no usage reporting. Peers are
# dialled by MagicDNS name; the NixOS side opens the port on tailscale0 only
# (modules/nixos/tailscale.nix).
#
# Left out: everything git ignores in any repo under ~ (see gitIgnored below),
# whatever home-manager manages (its symlinks point at per-host store paths),
# caches, games and models (PC only; Steam copies games over the LAN), and
# apps whose live databases break when synced while open on the other machine
# (browsers: use their own sync).
{
  lib,
  config,
  pkgs,
  ...
}:
let
  inherit (lib)
    filterAttrs
    mapAttrs
    mkEnableOption
    mkIf
    mkOption
    types
    ;
  cfg = config.modules.home-sync;
  devices = filterAttrs (_: id: id != "") cfg.devices;

  # Syncthing can't read .gitignore, but it can #include a pattern file. This
  # asks git for every ignored path in every repo under ~ (nested .gitignore,
  # .git/info/exclude and the global ignore all apply, exactly as in git) and
  # writes them there as anchored patterns. Ignored folders come back as one
  # entry, so huge build trees cost one line.
  #
  # alwaysSync exceptions are applied here rather than as Syncthing `!`
  # patterns: an unanchored `!` makes Syncthing walk every ignored folder
  # (SteamLibrary too), and a `!` can't reach into an ignored folder anyway.
  # A folder holding an exception is listed child by child instead.
  #
  # The same file also lists what home-manager links into ~ (its links point
  # at per-host store paths), read from the active generation on disk:
  # taking it from config.home.file would be circular, since the Syncthing
  # service built from these patterns is itself one of those files.
  gitIgnoredFile = ".local/state/home-sync/gitignored";
  syncthingGui = config.services.syncthing.guiAddress;
  hmFiles = "${config.xdg.stateHome}/home-manager/gcroots/current-home/home-files";
  anchoredExceptions = map (lib.removePrefix "/") (lib.filter (lib.hasPrefix "/") cfg.alwaysSync);
  globExceptions = lib.filter (p: !lib.hasPrefix "/" p) cfg.alwaysSync;
  gitIgnored = pkgs.writeShellApplication {
    name = "home-sync-gitignored";
    runtimeInputs = with pkgs; [
      git
      findutils
      coreutils
      gnused
      curl
      libxml2
    ];
    text = ''
      shopt -s nullglob dotglob
      home=$HOME
      out="$home/${gitIgnoredFile}"
      mkdir -p "$(dirname "$out")"
      tmp=$(mktemp "$out.XXXXXX")
      trap 'rm -f "$tmp"' EXIT

      anchored=(${lib.escapeShellArgs anchoredExceptions})
      specs=(${lib.escapeShellArgs (map (g: ":(glob)**/${g}") globExceptions)})
      # Exceptions inside these stay ignored (an exclude-only pathspec would
      # match everything, so only add them next to real ones).
      if ((''${#specs[@]})); then
        specs+=(':(exclude,glob)**/node_modules/**' ':(exclude,glob)**/.direnv/**' ':(exclude,glob)**/.devenv/**')
      fi

      # emit PATH (relative to ~, ignored by git): print it, unless it is or
      # holds something in keep, then recurse into its children.
      emit() {
        local e=$1 k c
        for k in "''${keep[@]}"; do
          [[ $e == "$k" || $e == "$k"/* ]] && return 0
        done
        for k in "''${keep[@]}"; do
          if [[ $k == "$e"/* && -d $home/$e && ! -L $home/$e ]]; then
            for c in "$home/$e"/*; do emit "''${c#"$home"/}"; done
            return 0
          fi
        done
        printf '/%s\n' "$e"
      }

      {
      # Find repos (.git is a dir, or a file for worktrees/submodules),
      # skipping trees that are big and never contain repos worth syncing.
      find "$home" \
        \( -path "$home/SteamLibrary" -o -path "$home/Games" -o -path "$home/.cache" \
           -o -path "$home/.local/share/Steam" -o -path "$home/.local/share/containers" \
           -o -path "$home/.local/share/docker" -o -name node_modules -o -name .direnv \
           -o -name .devenv \) -prune \
        -o -name .git -prune -printf '%h\0' 2>/dev/null |
        while IFS= read -r -d "" repo; do
          rel=''${repo#"$home"/}
          keep=("''${anchored[@]}")
          if ((''${#specs[@]})); then
            while IFS= read -r -d "" f; do
              [[ $f == */ ]] || keep+=("$rel/$f")
            done < <(git -C "$repo" ls-files -z --others --ignored --exclude-standard -- "''${specs[@]}" 2>/dev/null)
          fi
          while IFS= read -r -d "" p; do
            emit "$rel/''${p%/}"
          done < <(git -C "$repo" ls-files -z --others --ignored --exclude-standard --directory 2>/dev/null)
        done

      # What home-manager links into ~ (files under its home-files tree).
      if [ -d "${hmFiles}/" ]; then
        find "${hmFiles}/" -mindepth 1 \( -type l -o -type f \) -printf "/%P\n"
      fi
      } |
        # Escape Syncthing's pattern metacharacters; (?d) lets Syncthing delete
        # these when they're all that's left in a folder deleted on the peer.
        sed -e 's/[][\\*?{}]/\\&/g' -e 's/^/(?d)/' |
        LC_ALL=C sort -u >"$tmp"

      cmp -s "$tmp" "$out" && exit 0
      mv "$tmp" "$out"
      trap - EXIT

      # Changed: ask Syncthing to rescan now so it rereads the include
      # (best effort: it does so on its next scan anyway).
      for d in "''${XDG_STATE_HOME:-$home/.local/state}/syncthing" "''${XDG_CONFIG_HOME:-$home/.config}/syncthing"; do
        [ -e "$d/config.xml" ] || continue
        key=$(xmllint --xpath 'string(configuration/gui/apikey)' "$d/config.xml")
        curl -fsS -m 5 -X POST -H "X-API-Key: $key" \
          "http://${syncthingGui}/rest/db/scan?folder=home" >/dev/null || true
        break
      done
    '';
  };
in
{
  options.modules.home-sync = {
    enable = mkEnableOption "Syncthing sync of ~ between machines";

    devices = mkOption {
      type = types.attrsOf types.str;
      default = { };
      example = {
        legion = "ABCDEFG-...";
      };
      description = ''
        Syncthing device IDs by MagicDNS name (`syncthing device-id` on each
        machine). Empty IDs are skipped, so a machine can be listed before
        its ID is known.
      '';
    };

    alwaysSync = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [
        ".env"
        "/src/project/.scratch"
      ];
      description = ''
        Paths to sync even though git ignores them: local work kept out of
        commits, secrets, state. `/path` is relative to ~; anything else is a
        git glob matched at any depth (`.env`, `*.tfstate`). They only beat
        git's ignores, not the fixed list below (caches, node_modules, ...).
      '';
    };

    extraIgnores = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "More Syncthing ignore patterns (relative to ~).";
    };
  };

  config = mkIf cfg.enable {
    services.syncthing = {
      enable = true;
      overrideDevices = true;
      overrideFolders = true;
      settings = {
        options = {
          globalAnnounceEnabled = false;
          localAnnounceEnabled = false;
          relaysEnabled = false;
          natEnabled = false;
          urAccepted = -1;
        };

        devices = mapAttrs (name: id: {
          inherit id;
          addresses = [ "tcp://${name}:22000" ];
        }) devices;

        folders.home = {
          path = config.home.homeDirectory;
          label = "Home";
          devices = lib.attrNames devices;
          # Deleted or replaced files go to ~/.stversions for two weeks.
          versioning = {
            type = "trashcan";
            params.cleanoutDays = "14";
          };
          ignorePatterns = [
            "#include ${gitIgnoredFile}"

            # The include itself is per machine
            "/.local/state/home-sync"

            # Games: PC only
            "/SteamLibrary"
            "/Games"
            "/.local/share/Steam"
            "/.steam"
            "/.steampath"
            "/.steampid"

            # Caches and per-machine state
            "/.cache"
            "/.local/share/containers"
            "/.local/share/docker"
            "/.local/share/Trash"
            "/.local/state/wireplumber"
            "/.zcompdump*"
            "/core.*"

            # Nix and home-manager
            "/.nix-profile"
            "/.nix-defexpr"
            "/.local/state/nix"
            "/.local/state/home-manager"

            # Syncthing itself
            "/.config/syncthing"
            "/.local/state/syncthing"

            # Browsers (live databases)
            "/.mozilla"
            "/.config/mozilla" # newer Firefox keeps its profile here
            "/.config/google-chrome"
            "/.config/Bitwarden" # vault cache rewritten while open; it syncs through its own server

            # Discord: its Electron caches (rebuilt on launch)
            "/.config/discord/Cache"
            "/.config/discord/Code Cache"
            "/.config/discord/GPUCache"
            "/.config/discord/DawnGraphiteCache"
            "/.config/discord/DawnWebGPUCache"
            "/.config/discord/discord_asset_cache"

            # chronicle's session archive: stays on the machine running the
            # collector (users/mirza/linux.nix)
            "/.local/share/chronicle"

            # Live state each machine keeps for itself: open databases and
            # files rewritten constantly conflict when both sides run
            "/.local/share/zed" # Zed's databases and logs (settings are in ~/.config/zed)
            "/.local/share/opencode" # OpenCode's SQLite database
            "/.local/share/steam-config-nix"
            "/.local/state" # per-machine app state (dms, rom, ...)
            "/.zsh_history"

            # Runtimes and binaries apps download for themselves
            "/.local/share/zed/node"
            "/.local/share/GitKrakenCLI/versions"

            # Claude Code: sessions (projects/), memory, history, plugins
            # and settings.json sync, so `claude --resume` picks up a
            # session from the other machine. Per machine:
            "/.claude/.credentials.json" # OAuth tokens rotate: log in on each machine
            "/.claude.json" # rewritten by every running instance
            "/.claude/backups" # of .claude.json
            "/.claude/profile.json" # profile-switch link into this host's store
            "/.claude/sessions" # live session PIDs
            "/.claude/session-env"
            "/.claude/shell-snapshots"
            "/.claude/ide"
            "/.claude/daemon*"
            "/.claude/jobs"
            "/.claude/cache"
            "/.claude/telemetry"
            "/.claude/policy-limits*" # fetched and signed per machine
            "/.claude/remote-settings*"
            "/.claude/.last-cleanup"

            # Build outputs, anywhere. Normally gitignored too, but these
            # also cover the minutes before the next git scan (a path that
            # synced and became ignored later stays on the peer) and
            # folders outside any repo.
            "(?d)result"
            "(?d)result-*"
            "(?d).direnv"
            "(?d).devenv"
            "(?d)node_modules"
            "(?d).venv" # Python virtualenvs hold this machine's absolute paths
            "/.local/share/go/pkg" # module cache (GOPATH, users/mirza/default.nix)
          ]
          ++ cfg.extraIgnores;
        };
      };
    };

    # Syncthing refuses to load a folder whose #include is missing.
    home.activation.homeSyncGitIgnored = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      run mkdir -p "$HOME/${dirOf gitIgnoredFile}"
      run touch "$HOME/${gitIgnoredFile}"
    '';

    # Refresh the list before Syncthing starts and every 5 minutes after.
    systemd.user.services.home-sync-gitignored = {
      Unit = {
        Description = "List gitignored paths under ~ for Syncthing";
        Before = [ "syncthing.service" ];
      };
      Service = {
        Type = "oneshot";
        ExecStart = lib.getExe gitIgnored;
        Nice = 10;
        IOSchedulingClass = "idle";
      };
      Install.WantedBy = [ "syncthing.service" ];
    };
    systemd.user.timers.home-sync-gitignored = {
      Unit.Description = "Refresh gitignored paths for Syncthing";
      Timer = {
        OnActiveSec = "5min";
        OnUnitActiveSec = "5min";
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };
}
