{
  lib,
  pkgs,
  config,
  ...
}:
let
  inherit (lib)
    mkDefault
    mkIf
    mkOption
    types
    ;
  cfg = config.programs.vr;
  dk = cfg.psvr2.driverkit;
  build = pkgs.psvr2-monado.override { inherit (dk) handTracking; };
  handView = dk.handTracking && dk.handView != "off";

  # Environment both runtimes' copies of the driver read (DriverKit's
  # launcher sets these for each start; here they're fixed by the config).
  commonEnv = lib.filterAttrs (_: v: v != null) {
    PSVR2_REFRESH_HZ = dk.refreshRate;
    XRT_COMPOSITOR_SCALE_PERCENTAGE = if dk.renderScale == null then null else toString dk.renderScale;
    PSVR2_COLOR_CORRECTION = if dk.colorCorrection == null then null else toString dk.colorCorrection;
    PSVR2_DEFAULT_BRIGHTNESS = if dk.brightness == null then null else toString dk.brightness;
    PSVR2_FLOOR_HEIGHT = if dk.floorHeight == null then null else toString dk.floorHeight;
  };
  bool = b: if b then "1" else "0";

  # DriverKit's settings file: its five keys, as DriverKit's app writes them.
  settingsConf = pkgs.writeText "psvr2-driverkit-settings.conf" ''
    HAND_TRACKING=${bool dk.handTracking}
    LEGACY_CONTROLLER=${dk.legacyController}
    CAMERA_HALF=${bool dk.cameraHalf}
    CAMERA=${dk.camera}
    DIRECT_MODE=${bool dk.directMode}
  '';

  # WayVR's actions for the Sense controllers on Monado, DriverKit's block
  # (launcher-gui/src/wayvr_bindings.rs): WayVR's Touch actions on the Sense
  # buttons, show/hide on Options (right) or Create (left); with hand
  # tracking, bare hands too (pinch clicks, fist grabs, the left hand's
  # system gesture shows/hides).
  wayvrBlock = pkgs.writeText "wayvr-psvr2-block.json5" (
    ''
      // >>> PSVR2-DriverKit: PS VR2 Sense controllers (written by NixOS, modules/nixos/vr; anything outside these markers is yours)
      {
        profile: "/interaction_profiles/mndx/pssense_controller_mndx",
        pose: { left: "/user/hand/left/input/aim/pose", right: "/user/hand/right/input/aim/pose" },
        haptic: { left: "/user/hand/left/output/haptic", right: "/user/hand/right/output/haptic" },
        click: { left: "/user/hand/left/input/trigger/value", right: "/user/hand/right/input/trigger/value" },
        grab: { left: "/user/hand/left/input/squeeze/click", right: "/user/hand/right/input/squeeze/click" },
        scroll: { left: "/user/hand/left/input/thumbstick", right: "/user/hand/right/input/thumbstick" },
        show_hide: { left: "/user/hand/left/input/share_mndx/click", right: "/user/hand/right/input/options_mndx/click" },
        space_drag: { left: "/user/hand/left/input/system/click" },
        space_reset: { double_click: true, left: "/user/hand/left/input/system/click" },
        click_modifier_right: { left: "/user/hand/left/input/triangle_mndx/touch", right: "/user/hand/right/input/circle_mndx/touch" },
        click_modifier_middle: { left: "/user/hand/left/input/square_mndx/touch", right: "/user/hand/right/input/cross_mndx/touch" },
        move_mouse: { left: "/user/hand/left/input/trigger/touch", right: "/user/hand/right/input/trigger/touch" },
      },
    ''
    + lib.optionalString dk.handTracking ''
      {
        profile: "/interaction_profiles/ext/hand_interaction_ext",
        pose: { left: "/user/hand/left/input/aim/pose", right: "/user/hand/right/input/aim/pose" },
        click: { left: "/user/hand/left/input/pinch_ext/value", right: "/user/hand/right/input/pinch_ext/value", handsfree: "/user/hand/right/input/pinch_ext/value" },
        grab: { left: "/user/hand/left/input/grasp_ext/value", right: "/user/hand/right/input/grasp_ext/value", handsfree: "/user/hand/left/input/pinch_ext/value" },
        show_hide: { left: "/user/hand/left/input/system/click" },
      },
    ''
    + ''
      // <<< PSVR2-DriverKit
    ''
  );

  # Per user: DriverKit's settings file, the hand tracking models, WayVR's
  # block. Idempotent.
  userConfig = pkgs.writeShellApplication {
    name = "psvr2-driverkit-config";
    runtimeInputs = with pkgs; [
      coreutils
      diffutils
      gawk
    ];
    text = ''
      conf="''${XDG_CONFIG_HOME:-$HOME/.config}/PSVR2-DriverKit/settings.conf"
      if ! cmp -s ${settingsConf} "$conf"; then
        install -Dm644 ${settingsConf} "$conf"
        echo "wrote $conf"
      fi

      models="''${XDG_DATA_HOME:-$HOME/.local/share}/monado/hand-tracking-models"
      ${
        if dk.handTracking then
          ''
            if [ -L "$models" ] || [ ! -e "$models" ]; then
              if [ "$(readlink "$models" || true)" != ${build.handTrackingModels} ]; then
                mkdir -p "$(dirname "$models")"
                ln -sfn ${build.handTrackingModels} "$models"
                echo "linked $models"
              fi
            else
              echo "note: $models is a folder of your own: left as it is."
            fi
          ''
        else
          ''
            if [ -L "$models" ] && [[ "$(readlink "$models")" == /nix/store/* ]]; then
              rm "$models"
            fi
          ''
      }

      # WayVR's actions file: only the marked block is ever written; a file
      # without it (the user's own) is left alone.
      actions="''${XDG_CONFIG_HOME:-$HOME/.config}/wayvr/openxr_actions.json5"
      if [ ! -e "$actions" ]; then
        mkdir -p "$(dirname "$actions")"
        { echo "["; cat ${wayvrBlock}; echo "]"; } >"$actions"
        echo "wrote $actions"
      elif grep -q '^// >>> PSVR2-DriverKit' "$actions"; then
        new=$(mktemp "$actions.XXXXXX")
        awk -v block=${wayvrBlock} '
          /^\/\/ >>> PSVR2-DriverKit/ { while ((getline line < block) > 0) print line; skip = 1; next }
          skip && /^\/\/ <<< PSVR2-DriverKit/ { skip = 0; next }
          !skip { print }
        ' "$actions" >"$new"
        if cmp -s "$new" "$actions"; then rm -f "$new"; else mv -f "$new" "$actions"; echo "updated $actions"; fi
      else
        echo "note: $actions is your own (no PSVR2-DriverKit block): left as it is."
      fi
    '';
  };

  # The 3D hands in SteamVR whenever SteamVR runs (DriverKit's
  # launch-steamvr.sh starts it after vrserver): it waits for the driver's
  # hands and ends with SteamVR. In steam-run for SteamVR's client library.
  handViewLoop = pkgs.writeShellScript "psvr2-hand-view-loop" ''
    export XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    while :; do
      if ${pkgs.procps}/bin/pgrep -x vrserver >/dev/null; then
        ${config.programs.steam.package.run}/bin/steam-run \
          ${build}/steamvr_hand_view/psvr2-hand-view --profile ${dk.handView} || true
      fi
      sleep 5
    done
  '';
in
# The "driverkit" PS VR2 driver: PSVR2-DriverKit (pkgs/psvr2-monado), all
# native, our primary one. Its Monado fork serves both runtimes (vr-runtime):
#   - SteamVR: DriverKit's own SteamVR driver (driver_monado_psvr2, Monado
#     inside vrserver; SteamVR owns the display through a DRM lease), put on
#     SteamVR's driver list by psvr2-driver. Room setup in the headset
#     (SteamVR dashboard, Playspace); room commands: psvr2-room.
#   - Monado: monado-service (Monado build "driverkit") as the OpenXR
#     runtime, OpenVR games through xrizer; passthrough, skies, controller
#     models over WayVR.
#
# DriverKit's settings are its settings file's five keys (written per user
# from the options below) and environment variables its launcher sets for
# each start: here SteamVR's launch environment (steam-config-nix, when
# programs.games manages Steam) and monado-service's. Its own launcher GUI,
# builds, logs and recordings aren't used: Nix builds it, psvr2-doctor
# checks the setup.
{
  options.programs.vr.psvr2.driverkit = {
    refreshRate = mkOption {
      type = types.enum [
        "89.91"
        "119.88"
      ];
      default = "89.91";
      description = ''
        The panel's refresh rate (Hz), for the driver (PSVR2_REFRESH_HZ) and
        SteamVR (preferredRefreshRate) together: if they differ the panel
        runs at one and frames are paced for the other (judder).
      '';
    };
    renderScale = mkOption {
      type = types.nullOr types.ints.positive;
      default = null;
      example = 120;
      description = "Render resolution per eye, in percent (XRT_COMPOSITOR_SCALE_PERCENTAGE); null: the driver's.";
    };
    floorHeight = mkOption {
      type = types.nullOr types.float;
      default = null;
      example = 1.2;
      description = ''
        How far below the headset's position at power-on the floor is, in
        metres (PSVR2_FLOOR_HEIGHT, 1.6 by default: standing). The floor on
        Monado, and in SteamVR until a drawn room is placed. Set it to the
        height you usually power the headset on at (e.g. seated).
      '';
    };
    playAreaSize = mkOption {
      type = types.nullOr types.float;
      default = null;
      example = 3.0;
      description = "The default play area's side in metres before room setup (OVRD_PLAY_AREA_SIZE, 2 by default).";
    };
    legacyController = mkOption {
      type = types.enum [
        "touch"
        "vive"
        "knuckles"
        "native"
      ];
      default = "touch";
      description = "The controller older (legacy input) SteamVR games see the Sense controllers as.";
    };
    camera = mkOption {
      type = types.enum [
        "on"
        "noimages"
        "off"
      ];
      default = "on";
      description = "The headset cameras: tracking and Room View, tracking without pictures, or off (controllers rotation only).";
    };
    cameraHalf = mkOption {
      type = types.bool;
      default = false;
      description = "A lighter camera picture (half rate) for Room View.";
    };
    directMode = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Monado's compositor drives the headset in SteamVR instead of
        SteamVR's (for GPUs where SteamVR's output flickers, e.g. Intel Arc).
      '';
    };
    handTracking = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Bare-hand tracking from the headset's cameras (Mercury and MediaPipe;
        finger gestures, a left fist for the dashboard) and room
        recognition: builds DriverKit with OpenCV and onnxruntime and links
        the models in. Experimental (DriverKit's words); heavy (several
        hundred MB, several CPU cores while tracking).
      '';
    };
    handView = mkOption {
      type = types.enum [
        "off"
        "veil"
        "shadow"
        "glass"
        "skin"
        "natural"
        "clay"
        "shell"
        "ink"
      ];
      default = "veil";
      description = "With hand tracking: 3D hands in SteamVR (psvr2-hand-view) in this look, or off.";
    };
    passthrough = mkOption {
      type = types.bool;
      default = true;
      description = ''
        On Monado: the room from the headset's cameras behind WayVR (the
        headset button switches between it and the sky).
      '';
    };
    sky = mkOption {
      type = types.enum [
        "lake"
        "ridgeline"
        "clouds"
        "giant"
        "none"
      ];
      default = "lake";
      description = "On Monado: the sky behind WayVR (none: black).";
    };
    controllerModels = mkOption {
      type = types.bool;
      default = true;
      description = "On Monado: the controllers (and tracked hands) drawn over WayVR.";
    };
    colorCorrection = mkOption {
      type = types.nullOr types.float;
      default = null;
      description = "PSVR2_COLOR_CORRECTION; null: none.";
    };
    brightness = mkOption {
      type = types.nullOr types.float;
      default = null;
      description = "The panel's brightness (PSVR2_DEFAULT_BRIGHTNESS, 1.0 by default).";
    };
  };

  config = mkIf (cfg.enable && cfg.psvr2.enable && lib.elem "driverkit" cfg.psvr2.drivers) (
    lib.mkMerge [
      {
        programs.vr.monado.builds.driverkit = build;

        programs.vr.psvr2.available.driverkit = {
          key = "monado_psvr2";
          plugin = build.steamvrPlugin;
          monado = "driverkit";
        };

        # monado-service's (all builds share the service; upstream Monado
        # ignores what it doesn't know).
        systemd.user.services.monado.environment = commonEnv // {
          PSVR2_PASSTHROUGH = bool dk.passthrough;
          PSVR2_SKYBOX = dk.sky;
          PSVR2_CONTROLLER_MODELS = bool dk.controllerModels;
          PSVR2_HAND_TRACKING = bool dk.handTracking;
        };

        environment.systemPackages = [ userConfig ];
        programs.vr.userJobs.psvr2-driverkit-config = {
          description = "Write PSVR2-DriverKit's settings, hand tracking models and WayVR bindings";
          command = lib.getExe userConfig;
        };

        # What DriverKit's "Turn on PS VR2 features" and launch-steamvr.sh set.
        # Not set here: async reprojection and the Facet renderer, which the
        # driver manages itself per session (ovrn_provider.cpp
        # applyCompositorDefaults: async only with OVRN_ASYNC=1, Facet off as it
        # aborted the compositor on a user's PC). Harmless with the other drivers.
        programs.vr.steamvrSettings = {
          # Room View with the full camera picture, the camera near the
          # play-area walls.
          camera = {
            enableCamera = mkDefault true;
            roomView = mkDefault 1;
            roomViewStyle = mkDefault 4;
            enableCameraForCollisionBounds = mkDefault true;
          };
          steamvr.preferredRefreshRate = builtins.fromJSON dk.refreshRate; # "119.88" -> 119.88
        };
      }

      # SteamVR's launch environment, where the driver inside vrserver reads
      # them.
      (mkIf config.programs.games.enable {
        programs.steam.config.apps."250820".env =
          commonEnv
          // lib.optionalAttrs (dk.playAreaSize != null) {
            OVRD_PLAY_AREA_SIZE = toString dk.playAreaSize;
          };
      })

      (mkIf handView {
        systemd.services."psvr2-hand-view@" = {
          description = "3D hands in SteamVR (PSVR2-DriverKit) for %i";
          serviceConfig = {
            User = "%i";
            ExecStart = handViewLoop;
            Restart = "always";
            RestartSec = 5;
          };
        };
        systemd.targets.multi-user.wants = map (user: "psvr2-hand-view@${user.name}.service") (
          lib.filter (user: user.isNormalUser) (lib.attrValues config.users.users)
        );
      })
    ]
  );
}
