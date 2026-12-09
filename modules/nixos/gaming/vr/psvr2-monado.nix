# The "monado" PS VR2 driver: upstream Monado from git (nixpkgs-xr; the PS VR2
# driver came after the last release, nixpkgs' monado), native, the article's
# "native Monado driver". Headset 6DoF and eye tracking; the Sense
# controllers only track rotation with a PS VR2 (upstream feeds the
# headset's cameras to them only with a Rift, target_builder_psvr2.c), so
# they sit at the headset; no adaptive triggers, no Room View, no hot-plug
# (controllers on before the runtime starts).
#
# Like driverkit, both runtimes (vr-runtime):
#   - Monado: monado-service (Monado build "upstream") as the OpenXR runtime,
#     OpenVR games through xrizer.
#   - SteamVR: upstream Monado's own SteamVR driver (driver_monado, Monado
#     inside vrserver), put on SteamVR's driver list by psvr2-driver. Its
#     controllers show up as Oculus Touch controllers whose inputs carry
#     PlayStation names, so SteamVR's Touch bindings don't apply: no buttons
#     in SteamVR apps. Presenting them as Sense controllers needs a driver
#     patch (Sony's per-hand input names); driverkit does that.
{
  lib,
  pkgs,
  config,
  inputs,
  ...
}:
let
  cfg = config.programs.vr;
  # Ceres (with EigenSparse) for the constellation tracking the Sense
  # controller driver needs; without it Monado builds no Sense driver.
  monado = inputs.nixpkgs-xr.packages.${pkgs.stdenv.hostPlatform.system}.monado.overrideAttrs (old: {
    buildInputs = old.buildInputs ++ [ pkgs.ceres-solver ];
    # Its SteamVR driver names controllers by their serial, which the Sense
    # controllers don't have: SteamVR then never activates them (no pose,
    # no buttons). Their device names, (L) and (R), stand in.
    postPatch = (old.postPatch or "") + ''
      substituteInPlace src/xrt/state_trackers/steamvr_drv/ovrd_driver.cpp \
        --replace-fail 'strncpy(m_sSerialNumber, xdev->serial, XRT_DEVICE_NAME_LEN);' \
          'strncpy(m_sSerialNumber, xdev->serial[0] != 0 ? xdev->serial : xdev->str, XRT_DEVICE_NAME_LEN);'
    '';
  });
in
{
  config = lib.mkIf (cfg.enable && cfg.psvr2.enable && lib.elem "monado" cfg.psvr2.drivers) {
    programs.vr.monado.builds.upstream = monado;

    programs.vr.psvr2.available.monado = {
      key = "monado";
      plugin = "${monado}/share/steamvr-monado";
      monado = "upstream";
    };
  };
}
