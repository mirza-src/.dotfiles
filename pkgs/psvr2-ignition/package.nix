# The "ignition" PS VR2 route: Sony's own Windows SteamVR driver (from the
# PlayStation VR2 App on Steam) running under Proton through Ignition, with
# PSVR2Toolkit wrapped around it for Linux. Release files only, unpacked to
# share/psvr2-ignition/:
#   ignition/     Ignition v1.1.1 (Ignition-Linux-Windows.zip): the Linux
#                 SteamVR driver shim, the Wine server and its support scripts
#   toolkit/      PSVR2Toolkit v1.0.0-experimental-4 (PSVR2TK-win64-Ignition.zip):
#                 goes into the PS VR2 App's bin/win64, around Sony's driver
#   capi-apps/    the same release's CAPIApps-Linux.zip (CAPI test tool,
#                 legacy IPC server)
#   room-setup/   PSVR2Toolkit.UnitySetup v1.1.0 (Linux): room setup, needed
#                 for positional (6DoF) tracking
#   linux-fixes/  SteamVRLinuxFixes v0.2.1: a Vulkan layer for vrcompositor
#                 the PSVR2Toolkit wiki lists as required
# Applying them to the Steam library is modules/nixos/vr's
# psvr2-ignition-setup; Sony's files never come from here.
#
# Everything here runs inside Steam's runtime container or Wine (or, for the
# Linux apps, under steam-run), so nothing is patched: no patchelf, no
# patchShebangs (the scripts need the container's /bin/bash).
{
  lib,
  stdenvNoCC,
  fetchurl,
  unzip,
}:
let
  ignition = fetchurl {
    url = "https://github.com/BnuuySolutions/Ignition/releases/download/v1.1.1/Ignition-Linux-Windows.zip";
    hash = "sha256-943o0G8Dqvj3+WYJjAUcaHOAtj6N7ax4qRZPQb+hrn8=";
  };
  toolkit = fetchurl {
    url = "https://github.com/BnuuySolutions/PSVR2Toolkit/releases/download/v1.0.0-experimental-4/PSVR2TK-win64-Ignition.zip";
    hash = "sha256-6cbYuW2MBVM/YhlDY71GJc7TDe4FfShjFu0LqXpdYeQ=";
  };
  capiApps = fetchurl {
    url = "https://github.com/BnuuySolutions/PSVR2Toolkit/releases/download/v1.0.0-experimental-4/CAPIApps-Linux.zip";
    hash = "sha256-SqEV2yP84p0iPGCH8AVoAoLwQq614/QOpQKl79GmRcc=";
  };
  roomSetup = fetchurl {
    url = "https://github.com/BnuuySolutions/PSVR2Toolkit.UnitySetup/releases/download/v1.1.0/PSVR2Toolkit.UnitySetup-Linux.zip";
    hash = "sha256-XiI3c+ZhX3G5SWOTrp4ddN9DyrKjDmfhobOJ5MyK19o=";
  };
  linuxFixes = fetchurl {
    url = "https://github.com/BnuuySolutions/SteamVRLinuxFixes/releases/download/v0.2.1/VK_LAYER_BNUUY_steamvr_linux_fixes.zip";
    hash = "sha256-r2SaWqRbcyqimYnEAdI9kIjwE8EFwdlIk9dxkq3bbQU=";
  };
in
stdenvNoCC.mkDerivation {
  pname = "psvr2-ignition";
  version = "1.1.1-tk-1.0.0-experimental-4";

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;

  nativeBuildInputs = [ unzip ];

  installPhase = ''
    runHook preInstall
    d=$out/share/psvr2-ignition
    mkdir -p $d # unzip -d creates only the last level
    unzip -q ${ignition} -d $d/ignition
    unzip -q ${toolkit} -d $d/toolkit
    unzip -q ${capiApps} -d $d/capi-apps
    unzip -q ${roomSetup} -d $d/room-setup
    unzip -q ${linuxFixes} -d $d/linux-fixes
    # Zip permissions aren't to be relied on.
    chmod 755 $d/ignition/*.sh $d/ignition/proton \
      $d/capi-apps/psvr2_toolkit_capi_test $d/capi-apps/psvr2_toolkit_legacy_ipc_server \
      $d/room-setup/PSVR2Toolkit.UnitySetup.x86_64
    runHook postInstall
  '';

  meta = {
    description = "Ignition, PSVR2Toolkit and SteamVRLinuxFixes releases for Sony's PS VR2 SteamVR driver on Linux";
    homepage = "https://github.com/BnuuySolutions/PSVR2Toolkit/wiki/Linux-support";
    # The room setup app bundles Unity's player.
    license = with lib.licenses; [
      mit
      unfree
    ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
  };
}
