# Syncs a chosen set of folders under ~ between machines with Syncthing,
# peer to peer over the tailnet only: no global discovery, no relays, no
# usage reporting. Peers are dialled by MagicDNS name; the NixOS side opens
# the port on tailscale0 only (modules/nixos/tailscale.nix).
#
# Only the folders listed in `folders` sync, each as its own Syncthing
# folder; everything else in ~ stays on its machine. A folder can sit at a
# different path on some hosts, or stay off a host. The Linux hosts share one
# home-manager build, so which host this is gets decided at runtime (by
# hostname) by `home-sync apply`, which writes each folder's ignores and
# configures Syncthing through its REST API.
#
# Inside a folder, everything git ignores (in any repo in it) and whatever
# home-manager links there (store paths differ per host) stays out.
#
# `home-sync push PATH... [-t HOST]` copies something once to the other
# machines (rsync over SSH), for anything outside the synced folders.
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
  cfg = config.services.home-sync;
  devices = filterAttrs (_: id: id != "") cfg.devices;
  hostNames = lib.attrNames cfg.devices;
  folders = filterAttrs (_: f: f.enable) cfg.folders;

  # A folder's path on HOST (null: not there), and the hosts it syncs with.
  pathOn = host: f: f.hostPaths.${host} or f.path;
  isOn = host: f: (f.hosts == null || lib.elem host f.hosts) && pathOn host f != null;
  peers = f: lib.filter (h: devices ? ${h} && isOn h f) hostNames;

  # Per folder, next to Syncthing's own marker (never synced): the patterns
  # git and home-manager contribute, rewritten every run.
  includeFile = ".stfolder/home-sync-ignored";

  # Build outputs anywhere in a repo folder. Normally gitignored too, but
  # these also cover the minutes before the next git scan (a path that
  # synced and became ignored later stays on the peer).
  buildIgnores = [
    "(?d)result"
    "(?d)result-*"
    "(?d).direnv"
    "(?d).devenv"
    "(?d)node_modules"
    "(?d).venv" # Python virtualenvs hold this machine's absolute paths

    # The parts of .git each machine keeps for itself: leftovers of the last
    # fetch/merge/commit, live locks, caches git rebuilds, and hooks (devenv
    # writes them with this host's store paths). Objects, refs, config, logs
    # (the stash list) and the index sync, so the repo state is the same
    # everywhere.
    "(?d).git/FETCH_HEAD"
    "(?d).git/ORIG_HEAD"
    "(?d).git/COMMIT_EDITMSG"
    "(?d).git/*.lock"
    "(?d).git/**/*.lock"
    "(?d).git/gc.log"
    "(?d).git/gc.pid"
    "(?d).git/fsmonitor--daemon*"
    "(?d).git/hooks"
    "(?d).git/objects/info/commit-graph"
    "(?d).git/objects/info/commit-graphs"
    "(?d).git/objects/pack/multi-pack-index*"
  ];

  # Repos in folders that sync: every path any host uses for one.
  repoPaths = lib.unique (
    lib.concatMap (f: lib.filter (p: p != null) ([ f.path ] ++ lib.attrValues f.hostPaths)) (
      lib.attrValues (filterAttrs (_: f: f.gitIgnored) folders)
    )
  );

  # What each host syncs, by hostname: [{ id, label, path, devices, ... }].
  plan = pkgs.writeText "home-sync.json" (
    builtins.toJSON (
      lib.genAttrs hostNames (
        host:
        lib.mapAttrsToList (id: f: {
          inherit id;
          inherit (f) label gitIgnored;
          path = pathOn host f;
          devices = map (h: devices.${h}) (peers f);
          ignores = [
            "#include ${includeFile}"
          ]
          ++ lib.optionals f.gitIgnored buildIgnores
          ++ f.ignores;
        }) (filterAttrs (_: isOn host) folders)
      )
    )
  );

  syncthingGui = config.services.syncthing.guiAddress;
  hmFiles = "${config.xdg.stateHome}/home-manager/gcroots/current-home/home-files";
  anchoredExceptions = map (lib.removePrefix "/") (lib.filter (lib.hasPrefix "/") cfg.alwaysSync);
  globExceptions = lib.filter (p: !lib.hasPrefix "/" p) cfg.alwaysSync;
  # rsync on the receiving end: from Nix, wherever the host keeps it.
  remoteRsync = ''PATH="$HOME/.nix-profile/bin:/etc/profiles/per-user/$USER/bin:/run/current-system/sw/bin:$PATH" rsync'';

  home-sync = pkgs.writeShellApplication {
    name = "home-sync";
    # jq programs keep their $variables in single quotes.
    excludeShellChecks = [ "SC2016" ];
    runtimeInputs = with pkgs; [
      git
      findutils
      coreutils
      gnused
      curl
      jq
      libxml2
      rsync
    ];
    text = ''
      shopt -s nullglob dotglob
      home=$HOME
      plan=${plan}
      hosts=(${lib.escapeShellArgs hostNames})
      host=''${HOME_SYNC_HOST:-$(uname -n)}
      host=''${host%%.*}
      host=''${host,,}

      usage() {
        cat <<'EOF'
      Usage: home-sync push [-t HOST]... PATH...
             Copy PATHs (under ~) once to the same place under ~ on HOST
             (default: every other machine), over SSH.
             home-sync apply
             Write the synced folders' ignores and configure Syncthing
             (run by a timer every 5 minutes).
      EOF
      }

      die() {
        echo "home-sync: $*" >&2
        exit 1
      }

      # write_if_changed FILE < content: replace FILE, return 1 if unchanged.
      # The temporary file goes in the folder's .stfolder, which never syncs.
      write_if_changed() {
        local out=$1 tmp
        tmp=$(mktemp "$stdir/tmp.XXXXXX")
        cat >"$tmp"
        if cmp -s "$tmp" "$out"; then
          rm -f "$tmp"
          return 1
        fi
        mv "$tmp" "$out"
      }

      # Syncthing can't read .gitignore, so ask git for every ignored path in
      # every repo in the folder (nested .gitignore, .git/info/exclude and the
      # global ignore all apply, exactly as in git) and list them as anchored
      # patterns. Ignored folders come back as one entry, so huge build trees
      # cost one line.
      #
      # alwaysSync exceptions are applied here rather than as Syncthing `!`
      # patterns: an unanchored `!` makes Syncthing walk every ignored folder,
      # and a `!` can't reach into an ignored folder anyway. A folder holding
      # an exception is listed child by child instead.
      anchored=(${lib.escapeShellArgs anchoredExceptions})
      specs=(${lib.escapeShellArgs (map (g: ":(glob)**/${g}") globExceptions)})
      # Exceptions inside these stay ignored (an exclude-only pathspec would
      # match everything, so only add them next to real ones).
      if ((''${#specs[@]})); then
        specs+=(':(exclude,glob)**/node_modules/**' ':(exclude,glob)**/.direnv/**' ':(exclude,glob)**/.devenv/**')
      fi

      # emit PATH (relative to ~, ignored by git): print it relative to the
      # folder root, unless it is or holds something in keep, then recurse
      # into its children.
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
        printf '/%s\n' "''${e#"$root"/}"
      }

      # Patterns for the folder at ~/$root.
      ignored() {
        if [[ $git == true ]]; then
          # Repos: .git is a dir, or a file for worktrees/submodules.
          find "$home/$root" \
            \( -name node_modules -o -name .direnv -o -name .devenv -o -name .stfolder -o -name .stversions \) -prune \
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
            done || true
        fi
        # What home-manager links into the folder.
        if [ -d "${hmFiles}/$root" ]; then
          find "${hmFiles}/$root/" -mindepth 1 \( -type l -o -type f \) -printf "/%P\n" || true
        fi
      }

      # Claude Code names a project's directory after its path: ~/x is
      # -home-mirza-x on Linux, -Users-mirza-x on the Mac. Only -home-* syncs;
      # on the Mac each gets its local name as a symlink, and a project first
      # opened there moves over to its -home- name.
      claude_links() {
        local p=$home/.claude/projects u=''${home##*/} e h
        for e in "$p/-Users-$u"*; do
          h=$p/-home-$u''${e##*/-Users-"$u"}
          [[ -L $e || -e $h ]] || mv "$e" "$h"
        done
        for h in "$p/-home-$u"*; do
          e=$p/-Users-$u''${h##*/-home-"$u"}
          [[ -e $e ]] || ln -sfn "''${h##*/}" "$e"
        done
      }

      api() {
        local method=$1 path=$2
        shift 2
        curl -fsS -m 10 -X "$method" -K - "http://${syncthingGui}/rest/$path" "$@" <<<"header = \"X-API-Key: $apikey\""
      }

      apply() {
        jq -e --arg h "$host" 'has($h)' "$plan" >/dev/null ||
          die "host '$host' is not in services.home-sync.devices"
        local -A changed=()
        local f id
        mapfile -t mine < <(jq -c --arg h "$host" '.[$h][]' "$plan")

        # Ignores first, so Syncthing's first scan of a new folder already
        # skips what stays per machine.
        for f in "''${mine[@]}"; do
          id=$(jq -r .id <<<"$f")
          root=$(jq -r .path <<<"$f")
          git=$(jq -r .gitIgnored <<<"$f")
          stdir=$home/$root/.stfolder
          mkdir -p "$stdir"
          if ignored | sed -e 's/[][\\*?{}]/\\&/g' -e 's/^/(?d)/' | LC_ALL=C sort -u |
            write_if_changed "$home/$root/${includeFile}"; then
            changed[$id]=1
          fi
          if jq -r '.ignores[]' <<<"$f" | write_if_changed "$home/$root/.stignore"; then
            changed[$id]=1
          fi
        done

        local d
        apikey=
        for d in "''${XDG_STATE_HOME:-$home/.local/state}/syncthing" "''${XDG_CONFIG_HOME:-$home/.config}/syncthing" \
          "$home/Library/Application Support/Syncthing"; do
          if [ -e "$d/config.xml" ]; then
            apikey=$(xmllint --xpath 'string(configuration/gui/apikey)' "$d/config.xml")
            break
          fi
        done
        [ -n "$apikey" ] || die "no Syncthing config yet"
        local ready=0
        for _ in {1..30}; do
          if api GET system/ping >/dev/null 2>&1; then
            ready=1
            break
          fi
          sleep 2
        done
        ((ready)) || die "Syncthing API did not become ready at http://${syncthingGui}"
        local me current want have need
        me=$(api GET system/status | jq -r .myID)
        current=$(api GET config/folders)

        # Folders no longer synced here (files stay on disk).
        jq -r --argjson mine "$(jq -c --arg h "$host" '[.[$h][].id]' "$plan")" \
          '.[].id | select(. as $i | $mine | index($i) | not)' <<<"$current" |
          while IFS= read -r id; do
            echo "home-sync: removing folder $id"
            api DELETE "config/folders/$id" >/dev/null
          done

        # The fields we own, minus this device (Syncthing adds it itself).
        local proj='{label, path, devices: ([.devices[].deviceID | select(. != $me)] | sort), versioning: {type: .versioning.type, params: .versioning.params}}'
        for f in "''${mine[@]}"; do
          id=$(jq -r .id <<<"$f")
          # Deleted or replaced files go to <folder>/.stversions for two weeks.
          want=$(jq -c --arg home "$home" '{
            id, label, path: ($home + "/" + .path),
            devices: [.devices[] | {deviceID: .}],
            versioning: {type: "trashcan", params: {cleanoutDays: "14"}}
          }' <<<"$f")
          have=$(jq -c --arg id "$id" --arg me "$me" ".[] | select(.id == \$id) | $proj" <<<"$current")
          need=$(jq -c --arg me "$me" "$proj" <<<"$want")
          if [[ $have != "$need" ]]; then
            echo "home-sync: configuring folder $id"
            api PUT "config/folders/$id" -H 'Content-Type: application/json' -d "$want" >/dev/null
          elif [[ -v changed[$id] ]]; then
            # Rescan now so it rereads the ignores (it would on its next scan).
            api POST "db/scan?folder=$id" >/dev/null || true
          fi
        done

        if [[ $home == /Users/* ]]; then claude_links; fi
      }

      push() {
        local targets=() paths=() rels=() p abs t status=0
        while (($#)); do
          case $1 in
            -t | --to)
              targets+=("$2")
              shift 2
              ;;
            -h | --help)
              usage
              exit 0
              ;;
            --)
              shift
              paths+=("$@")
              break
              ;;
            *)
              paths+=("$1")
              shift
              ;;
          esac
        done
        ((''${#paths[@]})) || {
          usage >&2
          exit 2
        }
        if ((!''${#targets[@]})); then
          for t in "''${hosts[@]}"; do
            [[ $t == "$host" ]] || targets+=("$t")
          done
        fi
        for p in "''${paths[@]}"; do
          abs=$(realpath -s -- "$p")
          [ -e "$abs" ] || die "$p does not exist"
          [[ $abs == "$home"/* ]] || die "$p is not under ~"
          rels+=("''${abs#"$home"/}")
        done
        cd "$home"
        for t in "''${targets[@]}"; do
          echo "→ $t"
          rsync -aR --info=progress2 --rsync-path=${lib.escapeShellArg remoteRsync} -- "''${rels[@]}" "$t:" || status=1
        done
        return "$status"
      }

      case ''${1:-} in
        apply) apply ;;
        push)
          shift
          push "$@"
          ;;
        -h | --help | help) usage ;;
        *)
          usage >&2
          exit 2
          ;;
      esac
    '';
  };
in
{
  options.services.home-sync = {
    enable = mkEnableOption "Syncthing sync of chosen folders under ~ between machines";

    devices = mkOption {
      type = types.attrsOf types.str;
      # `syncthing device-id` on each machine.
      default = {
        legion = "SH2YJX3-A6LSNI2-Y4JREH4-XLM3W47-B3CUIMM-7BWWZON-WHTGANT-VSSTLAF";
        zephyrus = "KISVEKP-LYY6NDI-YMM366Y-KA3DMTB-K6MXXBW-VPPOSNX-RQOTLZN-JDIXRAP";
        macbook-pro = "66XACGN-E62CAJN-QU5I76G-ZDBCPMU-OUHKYBL-XQ5ZYOX-O6CGOYW-2KL2OQX";
      };
      example = {
        legion = "ABCDEFG-...";
      };
      description = ''
        Syncthing device IDs by hostname, which is also the MagicDNS name
        (`syncthing device-id` on each machine). Empty IDs are skipped, so a
        machine can be listed before its ID is known.
      '';
    };

    folders = mkOption {
      default = {
        src.path = "src";
        dotfiles.path = ".dotfiles"; # uncommitted work follows you
        documents.path = "Documents";

        # Sessions (projects/), memory, history, plugins and settings sync, so
        # `claude --resume` picks up a session from the other machine.
        claude = {
          path = ".claude";
          ignores = [
            "/projects/-Users-*" # Mac names for -home-* projects (claude_links)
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

        # Hermes Agent memories and skills; keep credentials, logs, caches,
        # live SQLite databases, and lock/PID files local to each machine.
        hermes = {
          path = ".hermes";
          gitIgnored = false;
          ignores = [
            "/.env"
            "/cache"
            "/logs"
            "*.lock"
            "*.pid"
            "*.db"
            "*.db-wal"
            "*.db-shm"
            "*.db-journal"
            "*.db.retired-wal-*"
            "gateway_state.json"
            "*.heartbeat"
            "ticker_heartbeat"
            "ticker_last_success"
            "/SOUL.md"
            "/USER.md"
            "/VOICE_GUIDE.md"
            "/MEMORY.md"
          ];
        };
      };
      example = {
        src.path = "src";
        documents = {
          path = "Documents";
          hostPaths.macbook-pro = "Documents/Synced";
        };
      };
      description = ''
        Folders to sync, by Syncthing folder ID (the same on every host).
        Anything not listed stays on its machine; `home-sync push` copies it
        once.
      '';
      type = types.attrsOf (
        types.submodule (
          { name, ... }:
          {
            options = {
              enable = mkOption {
                type = types.bool;
                default = true;
              };
              path = mkOption {
                type = types.strMatching "[^/].*";
                description = "Path relative to ~.";
              };
              hostPaths = mkOption {
                type = types.attrsOf (types.nullOr (types.strMatching "[^/].*"));
                default = { };
                example = {
                  macbook-pro = "Developer";
                  zephyrus = null;
                };
                description = "Path relative to ~ on particular hosts; null leaves it off that host.";
              };
              hosts = mkOption {
                type = types.nullOr (types.listOf types.str);
                default = null;
                description = "Hosts it syncs between (null: all of `devices`).";
              };
              label = mkOption {
                type = types.str;
                default = name;
              };
              gitIgnored = mkOption {
                type = types.bool;
                default = true;
                description = "Leave out what git ignores in repos inside it (and common build outputs).";
              };
              ignores = mkOption {
                type = types.listOf types.str;
                default = [ ];
                description = "More Syncthing ignore patterns, relative to the folder.";
              };
            };
          }
        )
      );
    };

    alwaysSync = mkOption {
      type = types.listOf types.str;
      default = [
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
      example = [
        ".env"
        "/src/project/.scratch"
      ];
      description = ''
        Paths to sync even though git ignores them: local work kept out of
        commits, secrets, state. `/path` is relative to ~; anything else is a
        git glob matched at any depth (`.env`, `*.tfstate`). They only beat
        git's ignores, not a folder's own `ignores` or the build outputs.
      '';
    };
  };

  config = mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions = lib.mapAttrsToList (id: f: {
          assertion = lib.all (h: cfg.devices ? ${h}) (
            (if f.hosts == null then [ ] else f.hosts) ++ lib.attrNames f.hostPaths
          );
          message = "services.home-sync.folders.${id}: hosts and hostPaths must name hosts in services.home-sync.devices";
        }) cfg.folders;

        # Syncthing's own files in a folder that is (or holds) a repo.
        programs.git.ignores = [
          ".stfolder"
          ".stignore"
          ".stversions"
        ];

        # In synced repos, git compares only size and mtime (which Syncthing
        # keeps) to tell whether a file changed. By default it also compares
        # inode, device and ctime, which differ on every machine, so an index
        # from another machine looked stale: each git status (an editor's,
        # say) rewrote it, the rewrite synced back, and the machines kept
        # trading .git/index and raising conflicts.
        programs.git.includes = map (p: {
          condition = "gitdir:~/${p}/";
          contents.core = {
            checkStat = "minimal";
            trustctime = false;
            # Both keep machine-specific state in the index.
            untrackedCache = false;
            fsmonitor = false;
          };
        }) repoPaths;

        home.packages = [
          home-sync
          pkgs.rsync # the receiving end of `home-sync push`
        ];

        services.syncthing = {
          enable = true;
          overrideDevices = true;
          # Folders differ per host, so `home-sync apply` manages them.
          overrideFolders = false;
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
          };
        };
      }

      # Apply once Syncthing is up, then every 5 minutes (new repos, ignores).
      (mkIf pkgs.stdenv.hostPlatform.isLinux {
        systemd.user.services.home-sync = {
          Unit = {
            Description = "Configure Syncthing folders and ignores for home-sync";
            After = [
              "syncthing.service"
              "syncthing-init.service"
            ];
          };
          Service = {
            Type = "oneshot";
            ExecStart = "${lib.getExe home-sync} apply";
            Nice = 10;
            IOSchedulingClass = "idle";
          };
          Install.WantedBy = [ "syncthing.service" ];
        };
        systemd.user.timers.home-sync = {
          Unit.Description = "Refresh home-sync's Syncthing folders and ignores";
          Timer = {
            OnActiveSec = "5min";
            OnUnitActiveSec = "5min";
          };
          Install.WantedBy = [ "timers.target" ];
        };
      })

      (mkIf pkgs.stdenv.hostPlatform.isDarwin {
        launchd.agents.home-sync = {
          enable = true;
          config = {
            ProgramArguments = [
              (lib.getExe home-sync)
              "apply"
            ];
            RunAtLoad = true;
            StartInterval = 300;
            ProcessType = "Background";
            LowPriorityIO = true;
            Nice = 10;
          };
        };
      })
    ]
  );
}
