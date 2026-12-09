{
  lib,
  pkgs,
  config,
  inputs,
  ...
}:
let
  inherit (lib)
    mkEnableOption
    mkIf
    mkMerge
    mkOption
    types
    ;
  cfg = config.programs.vr;
  normalUsers = lib.filter (user: user.isNormalUser) (lib.attrValues config.users.users);
  launcher = ".local/share/Steam/steamapps/common/SteamVR/bin/linux64/vrcompositor-launcher";
  builds = cfg.monado.builds;
  # nixpkgs-xr's from git: nixpkgs' release lacks XR_MNDX_psvr2_interaction, so
  # on Monado its Sense bindings (PSVR2-DriverKit's: Options shows/hides)
  # were refused for the Touch rebinding.
  wayvr = inputs.nixpkgs-xr.packages.${pkgs.stdenv.hostPlatform.system}.wayvr;

  # A native SteamVR app, run in steam-run (see the top).
  inSteamRun =
    pkg:
    let
      name = pkg.meta.mainProgram;
    in
    pkgs.symlinkJoin {
      inherit name;
      paths = [ pkg ];
      meta.mainProgram = name;
      nativeBuildInputs = [ pkgs.makeWrapper ];
      postBuild = ''
        rm $out/bin/${name}
        makeWrapper ${lib.getExe config.programs.steam.package.run} $out/bin/${name} \
          --add-flags ${lib.getExe pkg}
      '';
    };

  # Where Steam writes an app's manifest when an install or update finishes:
  # Steam's own library and, with programs.games, the shared one.
  manifests =
    id:
    [ "%h/.local/share/Steam/steamapps/appmanifest_${id}.acf" ]
    ++ lib.optional (
      config.programs.games.enable && config.programs.games.sharedLibrary != null
    ) "${config.programs.games.sharedLibrary}/steamapps/appmanifest_${id}.acf";

  steamTools = with pkgs; [
    coreutils
    findutils
    gawk
    gnugrep
    gnused
    jq
    procps
  ];

  # A command from shell scripts (steam-lib.sh first) with bash, zsh and fish
  # completions of its subcommands (`commands`: name -> description).
  mkCli =
    {
      name,
      text,
      commands,
      extraInputs ? [ ],
    }:
    let
      bin = pkgs.writeShellApplication {
        inherit name;
        # jq filters name their $variables in single quotes.
        excludeShellChecks = [
          "SC2016"
          "SC2329" # steam-lib.sh functions a script doesn't call
        ];
        runtimeInputs = steamTools ++ extraInputs;
        inherit text;
      };
      words = lib.attrNames commands;
      bash = pkgs.writeText "${name}.bash" ''
        complete -W ${lib.escapeShellArg (lib.concatStringsSep " " words)} ${name}
      '';
      zsh = pkgs.writeText "_${name}" (
        "#compdef ${name}\n"
        + (
          if words == [ ] then
            "_message 'no arguments'\n"
          else
            "_values 'command' ${
              lib.concatMapStringsSep " " (w: lib.escapeShellArg "${w}[${commands.${w}}]") words
            }\n"
        )
      );
      fish = pkgs.writeText "${name}.fish" (
        lib.concatMapStrings (w: ''
          complete -c ${name} -f -n __fish_use_subcommand -a ${w} -d ${lib.escapeShellArg commands.${w}}
        '') words
      );
    in
    pkgs.runCommand name { meta.mainProgram = name; } ''
      install -Dm755 ${lib.getExe bin} $out/bin/${name}
      install -Dm644 ${bash} $out/share/bash-completion/completions/${name}
      install -Dm644 ${zsh} $out/share/zsh/site-functions/_${name}
      install -Dm644 ${fish} $out/share/fish/vendor_completions.d/${name}.fish
    '';

  vrRuntime = mkCli {
    name = "vr-runtime";
    text = ''
      default_runtime=${cfg.runtime}
      default_monado=${if builds == { } then "none" else cfg.monado.default}
      xrizer_dir=${pkgs.xrizer}/lib/xrizer
      monado_manifest() {
        case "$1" in
        ${lib.concatStrings (
          lib.mapAttrsToList (n: p: ''
            ${n}) echo ${p}/share/openxr/1/openxr_monado.json ;;
          '') builds
        )}
        *) return 1 ;;
        esac
      }
    ''
    + builtins.readFile ./steam-lib.sh
    + builtins.readFile ./vr-runtime.sh;
    commands = {
      steamvr = "SteamVR for OpenVR and OpenXR games";
      monado = "Monado for OpenXR games, xrizer for OpenVR ones";
      apply = "set the chosen runtime again";
      status = "what's set and running";
    };
  };

  psvr2 = cfg.psvr2.available;
  psvr2Driver = mkCli {
    name = "psvr2-driver";
    text = ''
      default_driver=${cfg.psvr2.driver}
      drivers=${lib.escapeShellArg (lib.concatStringsSep " " (lib.attrNames psvr2))}
      vr_runtime=${lib.getExe vrRuntime}
      driver_info() {
        case "$1" in
        ${lib.concatStrings (
          lib.mapAttrsToList (n: d: ''
            ${n}) echo ${
              lib.escapeShellArgs [
                d.key
                (if d.plugin == null then "-" else d.plugin)
                d.monado
                (if d.setup == null then "-" else d.setup)
              ]
            } ;;
          '') psvr2
        )}
        *) return 1 ;;
        esac
      }
    ''
    + builtins.readFile ./steam-lib.sh
    + builtins.readFile ./psvr2-driver.sh;
    commands =
      lib.mapAttrs (
        n: _:
        {
          driverkit = "PSVR2-DriverKit, native (Monado fork)";
          ignition = "Sony's driver under Proton (SteamVR only)";
          monado = "upstream Monado, native (controllers rotation only)";
        }
        .${n}
      ) psvr2
      // {
        apply = "set the chosen driver up again";
        status = "what's chosen and registered";
      };
  };

  # psvr2-room: DriverKit's room commands (its SteamVR driver only).
  psvr2Room = mkCli {
    name = "psvr2-room";
    text = builtins.readFile ./steam-lib.sh + builtins.readFile ./psvr2-room.sh;
    commands = {
      shift = "move the playspace: X Y Z (metres) [YAW (degrees)]";
      reset = "undo the shifts";
      forget = "delete the saved playspace or room anchor";
      anchor-test = "(debug) universe 2 without a capture";
    };
  };

  psvr2Doctor = mkCli {
    name = "psvr2-doctor";
    text = ''
      psvr2_driver=${lib.getExe psvr2Driver}
      vr_runtime=${lib.getExe vrRuntime}
    ''
    + builtins.readFile ./steam-lib.sh
    + builtins.readFile ./psvr2-doctor.sh;
    commands = { };
    extraInputs = [
      pkgs.bluez
      pkgs.systemd
    ];
  };

  # monado-service of the build the user's headset driver picked
  # (~/.local/state/vr/monado), through that build's cap_sys_nice wrapper
  # (asynchronous reprojection); it records the build for vr-runtime.
  monadoDispatch = pkgs.writeShellScript "monado-service-dispatch" ''
    build=$(cat "''${XDG_STATE_HOME:-$HOME/.local/state}/vr/monado" 2>/dev/null || echo ${cfg.monado.default})
    case "$build" in
    ${lib.concatMapStrings (n: ''
      ${n}) ;;
    '') (lib.attrNames builds)}
    *) build=${cfg.monado.default} ;;
    esac
    echo "$build" >"$XDG_RUNTIME_DIR/vr-monado-build"
    exec ${config.security.wrapperDir}/monado-service-$build "$@"
  '';

  steamvrSettingsApply = pkgs.writeShellApplication {
    name = "steamvr-settings-apply";
    # jq filters name their $variables in single quotes.
    excludeShellChecks = [
      "SC2016"
      "SC2329" # steam-lib.sh functions a script doesn't call
    ];
    runtimeInputs = with pkgs; [
      coreutils
      gawk
      gnused
      jq
      procps
    ];
    text = ''
      settings_patch=${pkgs.writeText "steamvr-settings.json" (builtins.toJSON cfg.steamvrSettings)}
    ''
    + builtins.readFile ./steam-lib.sh
    + builtins.readFile ./steamvr-settings.sh;
  };
in
# VR headsets on SteamVR / Monado. The common part lives here; the PS VR2
# drivers in psvr2-ignition.nix, psvr2-driverkit.nix and psvr2-monado.nix.
# Everything per user (SteamVR's files are in ~/.local/share/Steam and
# ~/.config/openvr) is done by user services and commands in PATH, as
# zephyrus runs home-manager standalone. Two commands, with completions:
#   - vr-runtime: the runtime games get, SteamVR or Monado (generic).
#   - psvr2-driver: the PS VR2's SteamVR driver, and the Monado build with
#     it (each driver module adds its own).
# Both keep the user's choice in ~/.local/state/vr and set it again at boot,
# on rebuilds and after Steam updates; the options give the defaults.
#
# SteamVR's setup asks for root at every start (pkexec, which can't prompt
# from its container: "SteamVR setup is incomplete") to give its
# vrcompositor-launcher CAP_SYS_NICE, for asynchronous reprojection.
# steamvr-setcap does that instead, so the check passes. It doesn't bring
# async reprojection: NixOS' Steam runs in a bubblewrap FHS env with
# no_new_privs, which ignores file capabilities.
#
# SteamVR's desktop view comes from the Steam client, through the
# screencast portal (Steam runs with -pipewire: modules/nixos/gaming.nix).
#
# Native SteamVR apps, started by hand while SteamVR runs:
# - wayvr --show: a separate desktop overlay with its own panels.
# - videoframevr: VR video player with an in-headset library and player.
# VideoFrameVR decodes on the GPU (mpv, NVDEC), which Windows players under
# Proton can't.
# All in steam-run, as SteamVR's client libraries need libGL and others
# NixOS doesn't put on the host's library path.
{
  options.programs.vr = {
    enable = mkEnableOption "VR headsets: udev rules for XR hardware, SteamVR settings";

    userJobs = mkOption {
      internal = true;
      default = { };
      description = ''
        Per-user setup commands of the VR modules, run for every normal user
        at boot and on every rebuild (a system template unit: user units
        aren't restarted by a rebuild, nixpkgs#246611), and when Steam
        installs or updates one of `apps`, or one of `paths` changes (a user
        path unit). The commands are idempotent.
      '';
      type = types.attrsOf (
        types.submodule {
          options = {
            description = mkOption { type = types.str; };
            command = mkOption { type = types.str; };
            apps = mkOption {
              type = types.listOf types.str;
              default = [ ];
              description = "Steam app IDs whose install or update reruns it.";
            };
            paths = mkOption {
              type = types.listOf types.str;
              default = [ ];
              description = "More paths whose change reruns it (%h: the home).";
            };
          };
        }
      );
    };

    steamvrSettings = mkOption {
      type = types.attrsOf (types.attrsOf types.anything);
      default = { };
      example = {
        steamvr.enableLinuxVulkanAsync = true;
      };
      description = ''
        Keys merged into SteamVR's steamvr.vrsettings, by section, at login
        (and by `steamvr-settings-apply`) while SteamVR isn't running. Only
        these keys are set; the rest of the file stays as SteamVR and the
        user left it. The PS VR2 drivers add their own defaults.
      '';
    };

    runtime = mkOption {
      type = types.enum [
        "monado"
        "steamvr"
      ];
      default = "monado";
      description = ''
        The runtime before a user chooses one with `vr-runtime`: Monado
        (lighter; OpenVR games through xrizer) or SteamVR. Without a Monado
        build for the headset (Ignition), SteamVR.
      '';
    };

    wayvrWithSteamVR = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Keep wayvr running next to SteamVR (as DriverKit's "Start WayVR with
        SteamVR"): started once SteamVR's compositor runs, started again if
        it stops, gone with SteamVR. Its panels stay hidden (off SteamVR's
        dashboard) until shown: Options on the right Sense controller with
        PSVR2-DriverKit's bindings. On Monado, the PS button starts it.
      '';
    };

    monado = {
      builds = mkOption {
        internal = true;
        type = types.attrsOf types.package;
        default = { };
        description = ''
          Monado builds, by name: monado-service and vr-runtime use the one
          the user's headset driver picked (~/.local/state/vr/monado).
        '';
      };
      default = mkOption {
        internal = true;
        type = types.str;
        description = "The build before a headset driver picks one.";
      };
    };

    psvr2 = {
      enable = mkEnableOption "the PlayStation VR2 on Sony's PC adapter (DisplayPort + USB, Sense controllers over Bluetooth)";

      drivers = mkOption {
        type = types.listOf (
          types.enum [
            "ignition"
            "driverkit"
            "monado"
          ]
        );
        default = [
          "driverkit"
          "ignition"
          "monado"
        ];
        description = ''
          The PS VR2 drivers installed; `psvr2-driver` switches between them
          per user (one at a time: each claims the headset).

          - `driverkit`: PSVR2-DriverKit, a Monado fork, native Linux, as
            monado-service or its own SteamVR driver. Sense 6DoF from the
            headset's cameras, Room View, controllers connecting any time,
            smoother than Ignition here; no adaptive triggers or headset
            haptics.
          - `ignition`: Sony's own Windows SteamVR driver from the
            PlayStation VR2 App, run under Proton by Ignition, with
            PSVR2Toolkit (`psvr2-ignition-setup`). Sony's tracking, adaptive
            triggers, PCM haptics, eye calibration; SteamVR only, no Room
            View on Linux.
          - `monado`: upstream Monado from git, native, as monado-service or
            its own SteamVR driver. Sense controllers track rotation only
            (they sit at the headset); in SteamVR without buttons.
        '';
      };

      driver = mkOption {
        type = types.enum [
          "ignition"
          "driverkit"
          "monado"
        ];
        default = "driverkit";
        description = "The PS VR2 driver before a user chooses one with `psvr2-driver`.";
      };

      available = mkOption {
        internal = true;
        default = { };
        description = "What psvr2-driver needs of each installed driver (set by its module).";
        type = types.attrsOf (
          types.submodule {
            options = {
              key = mkOption {
                type = types.str;
                description = "Its SteamVR settings section, without driver_.";
              };
              plugin = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "Its SteamVR driver folder in the store; null: the PS VR2 App's.";
              };
              monado = mkOption {
                type = types.str;
                default = "none";
                description = "Its Monado build (programs.vr.monado.builds), or none.";
              };
              setup = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "A command run before switching to it.";
              };
            };
          }
        );
      };

      bluezSniffPatch = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Patch BlueZ so it no longer forces HID connections into active mode
          and lets them use sniff mode (RealSupremium's patch, which the
          PSVR2Toolkit wiki gives for poor Sense controller tracking: with
          both controllers at their highest poll rate the link becomes
          unstable otherwise). Applies to every Bluetooth HID device, and
          BlueZ is then built locally.
        '';
      };
    };
  };

  config = mkMerge [
    {
      assertions = [
        {
          assertion = cfg.psvr2.enable -> cfg.enable;
          message = "programs.vr.psvr2.enable needs programs.vr.enable.";
        }
        {
          assertion = cfg.psvr2.enable -> config.programs.steam.enable;
          message = "programs.vr.psvr2 needs Steam (programs.gaming.enable).";
        }
      ];
    }

    (mkIf cfg.enable {
      # Monado's xr-hardware rules (uaccess for headsets and controllers). The
      # PSVR2Toolkit wiki warns against distribution packages of it ("the left
      # controller won't work"), as they lagged behind; nixpkgs' 1.1.2 has the
      # same PS VR2 (054c:0cde) and Sense (054c:0e45/0e46, USB and Bluetooth
      # HID) rules as upstream main and DriverKit's own copy.
      services.udev.packages = [ pkgs.xr-hardware ];

      environment.systemPackages = map inSteamRun [
        wayvr
        pkgs.videoframevr
      ];

      # vrsetup.sh's getcap check (see top); again whenever Steam replaces
      # the file.
      systemd.services.steamvr-setcap = {
        description = "CAP_SYS_NICE for SteamVR's vrcompositor-launcher";
        wantedBy = [ "multi-user.target" ];
        path = [
          pkgs.libcap
          pkgs.gnugrep
        ];
        serviceConfig.Type = "oneshot";
        script = lib.concatMapStrings (user: ''
          f=${lib.escapeShellArg "${user.home}/${launcher}"}
          if [ -f "$f" ] && ! getcap "$f" | grep -q cap_sys_nice; then
            setcap cap_sys_nice=eip "$f"
            echo "set cap_sys_nice on $f"
          fi
        '') normalUsers;
      };
      systemd.paths.steamvr-setcap = {
        wantedBy = [ "multi-user.target" ];
        pathConfig.PathChanged = map (user: "${user.home}/${launcher}") normalUsers;
      };
    })

    (mkIf (cfg.enable && cfg.steamvrSettings != { }) {
      environment.systemPackages = [ steamvrSettingsApply ];
      programs.vr.userJobs.steamvr-settings = {
        description = "Merge NixOS' keys into SteamVR's settings";
        command = lib.getExe steamvrSettingsApply;
        apps = [ "250820" ]; # SteamVR
        # SteamVR rewrites it when it exits: merge again.
        paths = [ "%h/.local/share/Steam/config/steamvr.vrsettings" ];
      };
    })

    (mkIf (cfg.enable && cfg.userJobs != { }) {
      systemd.services = lib.mapAttrs' (
        name: job:
        lib.nameValuePair "${name}@" {
          description = "${job.description} for %i";
          restartTriggers = [ job.command ];
          serviceConfig = {
            Type = "exec"; # not holding up boot
            User = "%i";
            ExecStart = job.command;
          };
        }
      ) cfg.userJobs;
      systemd.targets.multi-user.wants = lib.concatLists (
        lib.mapAttrsToList (name: _: map (user: "${name}@${user.name}.service") normalUsers) cfg.userJobs
      );

      systemd.user.services = lib.mapAttrs (_: job: {
        inherit (job) description;
        unitConfig.ConditionUser = "!@system";
        serviceConfig = {
          Type = "oneshot";
          # Give Steam (or SteamVR, exiting) a moment to finish writing.
          ExecStartPre = "${pkgs.coreutils}/bin/sleep 10";
          ExecStart = job.command;
        };
      }) cfg.userJobs;
      systemd.user.paths = lib.mapAttrs (_: job: {
        description = "${job.description}, on Steam changes";
        wantedBy = [ "default.target" ];
        unitConfig.ConditionUser = "!@system";
        pathConfig.PathChanged = lib.concatMap manifests job.apps ++ job.paths;
      }) (lib.filterAttrs (_: job: job.apps != [ ] || job.paths != [ ]) cfg.userJobs);
    })

    (mkIf (cfg.enable && cfg.psvr2.enable) {
      assertions = [
        {
          assertion = lib.elem cfg.psvr2.driver cfg.psvr2.drivers;
          message = "programs.vr.psvr2.driver (${cfg.psvr2.driver}) isn't in programs.vr.psvr2.drivers.";
        }
      ];

      # The Sense controllers connect over Bluetooth only.
      hardware.bluetooth.enable = lib.mkDefault true;

      # The default driver's Monado build, else any.
      programs.vr.monado.default = lib.mkDefault (
        let
          own = psvr2.${cfg.psvr2.driver}.monado or "none";
        in
        if own != "none" then own else lib.head (lib.attrNames builds ++ [ "none" ])
      );

      environment.systemPackages = [
        psvr2Driver
        psvr2Doctor
      ]
      ++ lib.optional (lib.elem "driverkit" cfg.psvr2.drivers) psvr2Room;
      # The chosen driver set up again at boot, on rebuilds, and when Steam
      # installs or updates SteamVR, the PS VR2 App (an update puts Sony's
      # driver back over PSVR2Toolkit; Sony's Sense models) or Proton
      # Experimental (Ignition's).
      programs.vr.userJobs.psvr2-driver = {
        description = "Set the chosen PS VR2 driver up again";
        command = "${lib.getExe psvr2Driver} apply";
        apps = [
          "250820" # SteamVR
          "2580190" # PlayStation VR2 App
          "1493710" # Proton Experimental
        ];
        paths = [ "%h/.local/share/Steam/steamapps/common/PlayStation VR2 App/SteamVR_Plug-In/bin/win64" ];
      };
    })

    # The runtime switch, for every user at boot and on rebuilds (the chosen
    # runtime again: starting SteamVR makes it the OpenVR runtime). Never
    # fails the switch: it leaves things alone while SteamVR runs.
    (mkIf cfg.enable {
      environment.systemPackages = [ vrRuntime ];
      programs.vr.userJobs.vr-runtime = {
        description = "Set the chosen VR runtime again";
        command = "${lib.getExe vrRuntime} apply";
      };
    })

    # monado-service of the build the user's headset driver picked: one
    # cap_sys_nice wrapper per build (asynchronous reprojection), the
    # service starting the right one. The socket is the NixOS module's.
    (mkIf (cfg.enable && builds != { }) {
      services.monado = {
        enable = true;
        package = builds.${cfg.monado.default};
        # /etc/xdg/openxr/1/active_runtime.json: host apps. Steam's container
        # doesn't see /etc; vr-runtime sets the per-user one.
        defaultRuntime = true;
        highPriority = false; # the wrappers below instead
      };
      security.wrappers = lib.mapAttrs' (
        name: build:
        lib.nameValuePair "monado-service-${name}" {
          setuid = false;
          owner = "root";
          group = "root";
          capabilities = "cap_sys_nice+eip";
          source = lib.getExe' build "monado-service";
        }
      ) builds;
      systemd.user.services.monado = {
        serviceConfig.ExecStart = lib.mkForce "${monadoDispatch}";
        restartTriggers = lib.attrValues builds;
      };

      # Monado's socket for every Steam game (pressure-vessel's container
      # sees only what it's told to share), so OpenXR games, and OpenVR ones
      # through xrizer, reach monado-service when it's the runtime.
      # Steam's environment, so games inherit it.
      programs.gaming.steamProfile = ''
        export PRESSURE_VESSEL_FILESYSTEMS_RW="$XDG_RUNTIME_DIR/monado_comp_ipc''${PRESSURE_VESSEL_FILESYSTEMS_RW:+:$PRESSURE_VESSEL_FILESYSTEMS_RW}"
      '';
    })

    # The Sense controller's PS button starts the session while nothing VR
    # runs (pkgs/psvr2-launcher), following vr-runtime: SteamVR, or wayvr on
    # Monado (which starts monado-service through its socket). Per user from
    # a system template unit, so rebuilds start and restart it (user units:
    # not, nixpkgs#246611); it starts them in the user's session through the
    # user's systemd.
    (mkIf (cfg.enable && cfg.psvr2.enable) {
      systemd.services."psvr2-launcher@" = {
        description = "Start VR from a PS VR2 Sense controller's PS button for %i";
        path = [ pkgs.systemd ]; # systemd-run
        serviceConfig = {
          User = "%i";
          ExecStart = lib.escapeShellArgs (
            [
              (lib.getExe pkgs.psvr2-launcher)
              "-mode"
              "auto"
              "-steamvr"
              "${lib.getExe config.programs.steam.package} steam://rungameid/250820"
              "-wayvr"
              "${lib.getExe (inSteamRun wayvr)} --show"
            ]
            ++ lib.optionals cfg.wayvrWithSteamVR [
              "-wayvr-steamvr"
              (lib.getExe (inSteamRun wayvr))
            ]
          );
          Restart = "always";
          RestartSec = 5;
        };
      };
      systemd.targets.multi-user.wants = map (user: "psvr2-launcher@${user.name}.service") normalUsers;
    })

    # SteamVR and the PS VR2 App, installed for every user (programs.games),
    # in Steam's own library: SteamVR is native Linux, and Ignition patches
    # the PS VR2 App's files, which Windows' copy must not get. Neither gets
    # the games' wrappers (GameMode, MangoHud).
    (mkIf (cfg.enable && cfg.psvr2.enable && config.programs.games.enable) {
      programs.steam.config.apps = {
        "250820" = {
          name = "SteamVR";
          library = "local";
          useDefaults = false;
          # Its bundled Qt has only the xcb plugin and aborts on the session's
          # "wayland;xcb" fallback list: no status window (vrmonitor).
          env.QT_QPA_PLATFORM = "xcb";
        };
        "2580190" = {
          name = "PlayStation VR2 App";
          library = "local";
          useDefaults = false;
          desktopEntry.enable = false; # files for the drivers, not an app to start
        };
      };
    })

    # Native VR apps in Steam's library and SteamVR's (non-Steam shortcuts,
    # with their artwork), started from the headset like any VR game. Steam
    # starts them in its own FHS environment, which has what SteamVR's
    # client libraries need (steam-run elsewhere). Their own launcher entries
    # come with their packages.
    (mkIf (cfg.enable && config.programs.games.enable) {
      programs.steam.config.nonSteamApps.videoframevr =
        let
          art = "${pkgs.videoframevr}/share/videoframevr/steam";
        in
        {
          name = "VideoFrameVR";
          target = pkgs.videoframevr;
          inVrLibrary = true;
          desktopEntry.enable = false;
          artwork = {
            icon = "${art}/icon-256.png";
            cover = "${art}/cover.png";
            header = "${art}/wide.png";
            hero = "${art}/hero.png";
            logo = "${art}/logo.png";
          };
        };
    })

    (mkIf (cfg.enable && cfg.psvr2.enable && cfg.psvr2.bluezSniffPatch) {
      # modules/nixos/bluetooth.nix leaves the package alone; this is the only
      # place it's set.
      hardware.bluetooth.package = pkgs.bluez.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [
          # "input: Do not force active mode by default": clears
          # BT_POWER_FORCE_ACTIVE on HID sockets; input.conf's
          # [General] DisableForceActive (default true) switches it.
          (pkgs.fetchpatch2 {
            name = "bluez-input-do-not-force-active-mode.patch";
            url = "https://github.com/RealSupremium/bluez/commit/fadd6455d4e9716b6c724681e18cfb3d7a1704e4.patch";
            hash = "sha256-tdxx93U1wND+ZzDbQXqCeovP723oGFUD1fqffUEwpFc=";
          })
        ];
      });
    })
  ];
}
