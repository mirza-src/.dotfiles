# Mounting Windows NTFS volumes on Linux (`ntfs3`).
#
# ntfs3 only mounts read-write after a full Windows shutdown (run
# `powercfg /hibernate off` in Windows to disable hibernation and Fast Startup).
# Use `binds` to expose a single subfolder (e.g. `C:\Shared` -> `/mnt/shared`)
# without exposing Windows system directories.
#
# ntfs3 keeps the Linux owner and mode of each file Linux creates (the creator's,
# minus their umask), so a plain bind leaves other users' files read-only.
# `groupWritable` binds go through bindfs instead: every file shows as group
# `users`, group read-write, and chmod/chown are ignored. It's FUSE, so slower;
# a plain bind of a subfolder mounted over it (a Steam library) skips that.
{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.storage.windows;
  bindType = lib.types.coercedTo lib.types.str (subpath: { inherit subpath; }) (
    lib.types.submodule {
      options = {
        subpath = lib.mkOption {
          type = lib.types.str;
          description = "Subfolder inside the NTFS mount.";
        };
        groupWritable = lib.mkEnableOption "bindfs: group users, group read-write for every file";
      };
    }
  );
  anyGroupWritable = lib.any (disk: lib.any (b: b.groupWritable) (lib.attrValues disk.binds)) (
    lib.attrValues cfg.mounts.ntfs
  );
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
                type = lib.types.attrsOf bindType;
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
        // lib.mapAttrs (_: bind: {
          device = "${disk.mountPoint}/${lib.removePrefix "/" bind.subpath}";
          fsType = if bind.groupWritable then "fuse.bindfs" else "none";
          options =
            (
              if bind.groupWritable then
                [
                  "allow_other"
                  "force-group=users"
                  # ':' separates bindfs permission rules inside fstab options.
                  "perms=ug+rw:o-w"
                  "create-with-perms=ug+rw:o-w" # also on disk, for plain binds
                  "chmod-ignore"
                  "chown-ignore"
                  "chgrp-ignore"
                ]
              else
                [ "bind" ]
            )
            ++ [
              "nofail"
              "x-systemd.requires-mounts-for=${disk.mountPoint}"
              "x-systemd.automount"
            ];
        }) disk.binds
      ) cfg.mounts.ntfs
    );
    system.fsPackages = lib.optional anyGroupWritable pkgs.bindfs;
  };
}
