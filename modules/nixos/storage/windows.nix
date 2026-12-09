# Mounting Windows NTFS volumes on Linux (`ntfs3`).
#
# ntfs3 only mounts read-write after a full Windows shutdown (run
# `powercfg /hibernate off` in Windows to disable hibernation and Fast Startup).
# Use `binds` to expose a single subfolder (e.g. `C:\Shared` -> `/mnt/shared`)
# without exposing Windows system directories.
{
  lib,
  config,
  ...
}:
let
  cfg = config.storage.windows;
in
{
  options.storage.windows = {
    mounts.ntfs = lib.mkOption {
      default = { };
      description = "Windows NTFS disks Linux mounts (writable by the users group).";
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, ... }:
          {
            options = {
              device = lib.mkOption {
                type = lib.types.str;
                example = "/dev/disk/by-uuid/5CB0D388B0D366D4";
                description = "The NTFS partition.";
              };
              mountPoint = lib.mkOption {
                type = lib.types.str;
                default = "/mnt/${name}";
                description = "Where Linux mounts the partition.";
              };
              binds = lib.mkOption {
                type = lib.types.attrsOf lib.types.str;
                default = { };
                example = {
                  "/mnt/shared" = "Shared";
                };
                description = "Subfolders inside the NTFS mount to bind-mount elsewhere (mountPoint = relativeSubpath).";
              };
            };
          }
        )
      );
    };
  };

  config = {
    fileSystems = lib.mkMerge (
      lib.mapAttrsToList (
        _: disk:
        {
          ${disk.mountPoint} = {
            inherit (disk) device;
            fsType = "ntfs3";
            options = [
              "rw"
              "uid=0"
              "gid=100" # users
              "umask=0002"
              "windows_names" # no names Windows can't open
              "nofail"
              "x-systemd.automount" # mounted on first access
            ];
          };
        }
        // lib.mapAttrs (_: subpath: {
          device = "${disk.mountPoint}/${lib.removePrefix "/" subpath}";
          fsType = "none";
          options = [
            "bind"
            "nofail"
            "x-systemd.requires-mounts-for=${disk.mountPoint}"
            "x-systemd.automount"
          ];
        }) disk.binds
      ) cfg.mounts.ntfs
    );
  };
}
