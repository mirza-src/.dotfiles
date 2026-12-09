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
    ;
  cfg = config.programs.gaming;
in
{
  imports = [
    inputs.nix-gaming.nixosModules.platformOptimizations
  ];

  options.programs.gaming = {
    enable = mkEnableOption "gaming optimizations and tools";

    steamProfile = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = ''
        Shell lines run in Steam's environment at its start (the package's
        extraProfile), e.g. exports every game inherits.
      '';
    };

    steamPreBwrapCmds = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "Shell lines run before Steam's bwrap sandbox starts.";
    };

    steamBwrapArgs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Extra arguments passed to Steam's bwrap sandbox.";
    };
  };

  config = mkIf cfg.enable {
    hardware.steam-hardware.enable = true;
    programs.gamemode.enable = true;
    programs.gamescope = {
      enable = true;
      capSysNice = true;
    };
    programs.steam = {
      enable = true;
      package = pkgs.steam.override {
        # Desktop capture through the screencast portal (SteamVR's desktop
        # view, Remote Play); without it Steam only captures X11 and the
        # desktop view stays green under a Wayland compositor.
        extraArgs = "-pipewire";
        extraProfile = cfg.steamProfile;
        extraPreBwrapCmds = cfg.steamPreBwrapCmds;
        extraBwrapArgs = cfg.steamBwrapArgs;
        extraPkgs =
          pkgs: with pkgs; [
            gamescope
            mangohud
          ];
      };

      platformOptimizations.enable = true;
      gamescopeSession.enable = true;
      gamescopeSession.args = [
        "--adaptive-sync" # VRR support
        "--hdr-enabled" # HDR support
        "--mangoapp" # performance overlay
        "--rt" # Use realtime scheduling
        # Integrated GPU
        # "--prefer-vk-device"
        # "1002:150e"
      ];
      remotePlay.openFirewall = true; # Open ports in the firewall for Steam Remote Play
      localNetworkGameTransfers.openFirewall = true; # Open ports in the firewall for Steam Local Network Game Transfers
    };

    # gamescope itself comes from programs.gamescope.
    environment.systemPackages = [ pkgs.mangohud ];
  };
}
