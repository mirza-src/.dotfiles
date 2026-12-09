{
  lib,
  pkgs,
  config,
  ...
}:
let
  inherit (lib) mkDefault mkIf;
  cfg = config.programs.vr;
  files = "${pkgs.psvr2-ignition}/share/psvr2-ignition";
  steamRun = "${config.programs.steam.package.run}/bin/steam-run";

  setup = pkgs.writeShellApplication {
    name = "psvr2-ignition-setup";
    # jq filters name their $variables in single quotes.
    excludeShellChecks = [
      "SC2016"
      "SC2329" # steam-lib.sh functions a script doesn't call
    ];
    runtimeInputs = with pkgs; [
      coreutils
      diffutils
      findutils
      gawk
      gnused
      jq
      procps
    ];
    text = ''
      ign_pkg=${files}
      steam_run=${steamRun}
    ''
    + builtins.readFile ./steam-lib.sh
    + builtins.readFile ./ignition-setup.sh;
  };

  # PSVR2Toolkit's Linux apps are prebuilt for a regular distribution: run
  # them in Steam's FHS environment.
  steamRunApp =
    name: path:
    pkgs.writeShellScriptBin name ''
      exec ${steamRun} ${path} "$@"
    '';
in
# The "ignition" PS VR2 driver: Sony's Windows SteamVR driver (PlayStation
# VR2 App, Steam app 2580190) under Proton through Ignition, with
# PSVR2Toolkit (pkgs/psvr2-ignition). psvr2-ignition-setup puts it all into
# the Steam library when psvr2-driver switches to it, and again at boot,
# rebuilds and Steam updates while it's the driver (an update of the app puts
# Sony's driver back).
#
# SteamVR, Proton Experimental and the PlayStation VR2 App come from
# programs.games (else install them in Steam once; setup links Proton to where
# Ignition looks for it). Start SteamVR once, then `psvr2-room-setup` for the
# play area (positional
# tracking needs it). Per the wiki: no SteamVR Room View, no Sony apps, and
# in SteamVR's add-ons "Gamepad Support" must be off (set below).
{
  config = mkIf (cfg.enable && cfg.psvr2.enable && lib.elem "ignition" cfg.psvr2.drivers) {
    # Ignition runs Sony's driver with Proton Experimental (setup links it
    # into Steam's own folder if Steam put it elsewhere).
    programs.steam.config.apps."1493710" = mkIf config.programs.games.enable {
      name = "Proton Experimental";
      library = "local";
      useDefaults = false;
      desktopEntry.enable = false; # a compatibility tool, nothing to start
    };

    environment.systemPackages = [
      setup
      (steamRunApp "psvr2-room-setup" "${files}/room-setup/PSVR2Toolkit.UnitySetup.x86_64")
    ];

    programs.vr.psvr2.available.ignition = {
      key = "playstation_vr2";
      setup = lib.getExe setup;
    };

    programs.vr.steamvrSettings = {
      # The PSVR2Toolkit wiki's "best experience" settings.
      steamvr = {
        enableLinuxVulkanAsync = mkDefault true;
        useFacetRenderer = mkDefault true;
      };
      # SteamVR's "Gamepad Support" add-on (driver "gamepad"): the wiki's
      # first fix for Sense controllers not showing up.
      driver_gamepad.enable = mkDefault false;
    };
  };
}
