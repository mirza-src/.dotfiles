# PSVR2-DriverKit's Monado fork (github.com/mkooner/PSVR2-DriverKit, monado/):
# Monado's PS VR2 headset and Sense controller drivers extended with Sense
# 6DoF (the headset's on-board LED detection fed into Monado's constellation
# tracker), plus DriverKit's own native SteamVR driver built on them
# (share/steamvr-monado-psvr2, driver_monado_psvr2). One build serves both
# paths: monado-service / OpenXR, and the SteamVR driver.
#
# Built from nixpkgs' monado with the configuration of DriverKit's own
# build-driver.sh: PS VR2 + Sense (+ simulated) drivers; OpenCV and
# onnxruntime only with handTracking (Mercury/MediaPipe hand tracking and the
# room recognition need them; their models: passthru.handTrackingModels), no
# GStreamer, SDL2, debug GUI, SLAM, RealSense, Bluetooth
# (BLE) or hidapi drivers. Not done: build-driver.sh's library bundling
# (OVRN_BUNDLE_LIBS) for Steam's runtime container. It needs the Steam
# runtime at build time, and isn't needed here: pressure-vessel shares /nix
# read-only into the container (steam-runtime-tools, pressure-vessel/
# runtime.c, framework_paths), so the store paths in the RPATH resolve there.
#
# Distinct name on purpose: a local `monado` would replace nixpkgs' (overlay.nix).
{
  lib,
  monado,
  fetchFromGitHub,
  fetchurl,
  runCommand,
  ceres-solver,
  # Bare-hand tracking (and room recognition): OpenCV and onnxruntime.
  handTracking ? false,
}:
let
  rev = "4834ffa96c7425b723d1fe554169bcf396897d86";
  # Packages nixpkgs' monado brings for drivers and features this build
  # switches off (see cmakeFlags), left out so CMake can't pick them up.
  unused = [
    "bluez"
    "gst-plugins-base"
    "gstreamer"
    "hidapi"
    "librealsense"
    "libsurvive"
    "sdl2-compat" # SDL2
  ]
  ++ lib.optionals (!handTracking) [
    "onnxruntime"
    "opencv"
  ];
in
monado.overrideAttrs (
  finalAttrs: old: {
    pname = "psvr2-monado" + lib.optionalString handTracking "-hands";
    # v0.3 was released 2026-11-29; this is main a week later.
    version = "0.3-unstable-2026-12-05";

    src = fetchFromGitHub {
      owner = "mkooner";
      repo = "PSVR2-DriverKit";
      inherit rev;
      hash = "sha256-/NHsJASvfmtYTU4WPtsWpeqjs7gHIKtsA6To5pbxK9E=";
    };
    sourceRoot = "${finalAttrs.src.name}/monado";

    # nixpkgs' patch is for Monado 25.1.0; the fork is newer.
    patches = [ ];

    buildInputs =
      lib.filter (p: !(lib.elem (lib.getName p) unused)) old.buildInputs
      # Constellation tracking (XRT_MODULE_CONSTELLATION_TRACKING), which the
      # Sense driver depends on, needs Ceres >= 2.1 with EigenSparse.
      ++ [ ceres-solver ];

    cmakeFlags = old.cmakeFlags ++ [
      # No .git in the source: give the version string git describe would.
      (lib.cmakeFeature "GIT_DESC" "DriverKit-${builtins.substring 0 9 rev}")
      (lib.cmakeBool "XRT_FEATURE_STEAMVR_PLUGIN" true)
      (lib.cmakeBool "XRT_FEATURE_OPENXR" true)
      (lib.cmakeBool "XRT_BUILD_DRIVER_PSVR2" true)
      (lib.cmakeBool "XRT_BUILD_DRIVER_PSSENSE" true)
      (lib.cmakeBool "XRT_BUILD_DRIVER_SIMULATED" true)
      # The rest as build-driver.sh's OFF list (and --no-hand-tracking).
      (lib.cmakeBool "XRT_HAVE_GST" false)
      (lib.cmakeBool "XRT_HAVE_SDL2" false)
      (lib.cmakeBool "XRT_OPENCV_HIGHGUI" false)
      (lib.cmakeBool "XRT_FEATURE_DEBUG_GUI" false)
      (lib.cmakeBool "XRT_FEATURE_SLAM" false)
      (lib.cmakeBool "XRT_FEATURE_RENDERDOC" false)
      (lib.cmakeBool "XRT_HAVE_BLUETOOTH" false)
      (lib.cmakeBool "XRT_HAVE_HIDAPI" false)
      (lib.cmakeBool "XRT_HAVE_REALSENSE" false)
      (lib.cmakeBool "XRT_BUILD_DRIVER_EUROC" false)
      (lib.cmakeBool "XRT_FEATURE_RECOLOR_CAMERA" false)
      (lib.cmakeBool "XRT_HAVE_SYSTEM_CJSON" false)
      (lib.cmakeBool "XRT_HAVE_OPENCV" handTracking)
      (lib.cmakeBool "XRT_HAVE_ONNXRUNTIME" handTracking)
      (lib.cmakeBool "OVRN_BUNDLE_LIBS" false)
    ];

    # The SteamVR driver reads room commands (shift, reset, forget) from a
    # file in $XDG_RUNTIME_DIR, which Steam's runtime container keeps private:
    # nothing outside SteamVR can write it. Monado's config folder (next to
    # its room files, in the home, which the container shares) instead.
    postPatch = (old.postPatch or "") + ''
      substituteInPlace src/xrt/state_trackers/steamvr_psvr2/ovrn_room_state.hpp \
        --replace-fail 'm_command_path = std::string(runtime_dir) + "/monado-room-command";' \
          'u_file_get_path_in_config_dir("room-command", path, sizeof(path)); m_command_path = path;'
    '';

    # Two programs of its own the build makes but doesn't install: the hands
    # and controllers drawn over WayVR (monado-service starts it from
    # <bin>/../steamvr_hand_view, models_program.c) and the 3D hands in SteamVR.
    postInstall = (old.postInstall or "") + ''
      install -Dm755 -t $out/steamvr_hand_view \
        src/xrt/targets/steamvr_hand_view/psvr2-xr-models \
        src/xrt/targets/steamvr_hand_view/psvr2-hand-view
    '';

    # nixpkgs' update script and NixOS test are for upstream Monado.
    passthru = {
      inherit handTracking;
      # What Monado reads from ~/.local/share/monado/hand-tracking-models:
      # Mercury's two models (Monado's hand-tracking-models, pinned by hash as
      # build-driver.sh does; no license stated, so fetched, not vendored) and
      # MediaPipe's from DriverKit's repository (models/mediapipe, NOTICE).
      handTrackingModels = runCommand "psvr2-hand-tracking-models" { } (
        ''
          mkdir -p $out
          cp ${finalAttrs.src}/models/mediapipe/*.onnx $out/
        ''
        + lib.concatStrings (
          lib.mapAttrsToList
            (name: hash: ''
              cp ${
                fetchurl {
                  url = "https://gitlab.freedesktop.org/monado/utilities/hand-tracking-models/-/raw/master/${name}";
                  inherit hash;
                }
              } $out/${name}
            '')
            {
              "grayscale_detection_160x160.onnx" = "sha256-HxoDmiZuE9wYa7iEQw69nIIWvdpoCrCKUz1MZx8n7TY=";
              "grayscale_keypoint_jan18.onnx" = "sha256-QMDapZjO25k7VP/xdoUjG3Rl1ts0JlbEAbAcICnv0dU=";
            }
        )
      );
      # The SteamVR driver folder (driver.vrdrivermanifest, bin/, resources/).
      steamvrPlugin = "${finalAttrs.finalPackage}/share/steamvr-monado-psvr2";
    };

    meta = old.meta // {
      description = "Monado with PSVR2-DriverKit's PS VR2 and Sense drivers and native SteamVR driver";
      homepage = "https://github.com/mkooner/PSVR2-DriverKit";
      mainProgram = "monado-service";
      maintainers = [ ];
    };
  }
)
