# macOS half of services.nix-share (declared in ../common/nix-share.nix):
# harmonia as a launchd daemon (nix-darwin has no module for it, and
# nix-serve is broken on Darwin). It talks to the nix-daemon socket.
# Mostly useful for what is the same on every platform (sources, fixed-output
# downloads); the Linux machines can't use the Mac's own builds.
{
  lib,
  pkgs,
  config,
  ...
}:
let
  cfg = config.services.nix-share;
  harmoniaConfig = (pkgs.formats.toml { }).generate "harmonia.toml" {
    bind = "[::]:${toString cfg.cache.port}";
    workers = 4;
    max_connection_rate = 256;
    priority = 30;
  };
in
{
  config = lib.mkIf cfg.cache.enable {
    launchd.daemons.harmonia = {
      serviceConfig = {
        ProgramArguments = [ (lib.getExe pkgs.harmonia) ];
        EnvironmentVariables = {
          CONFIG_FILE = "${harmoniaConfig}";
          SIGN_KEY_PATHS = cfg.cache.secretKeyFile;
          HOME = "/var/empty";
        };
        RunAtLoad = true;
        KeepAlive = true;
        StandardErrorPath = "/var/log/harmonia.log";
      };
    };
  };
}
