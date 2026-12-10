# Met.3D (pkgs/met3d.nix) for every user. Its working dir is hardcoded to
# ~/met3d; with sharedDir set, that links to one folder all users share.
{
  pkgs,
  lib,
  config,
  ...
}:
let
  cfg = config.programs.met3d;
in
{
  options.programs.met3d = {
    enable = lib.mkEnableOption "Met.3D";
    sharedDir = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/mnt/shared/met3d";
      description = "Folder every normal user's ~/met3d links to; null leaves ~/met3d per user.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ pkgs.met3d ];

    systemd.tmpfiles.rules = lib.optionals (cfg.sharedDir != null) (
      [ "d ${cfg.sharedDir} 0775 root users -" ]
      ++ map (user: "L ${user.home}/met3d - - - - ${cfg.sharedDir}") (
        lib.attrValues (lib.filterAttrs (_: user: user.isNormalUser) config.users.users)
      )
    );
  };
}
