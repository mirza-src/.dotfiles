inputs: final: prev:
let
  inherit (prev) lib;
  localPackages = lib.packagesFromDirectoryRecursive {
    inherit (final) callPackage newScope;
    directory = ./pkgs;
  };

  # Kernel modules from ./pkgs-kernel, as an extension for a kernel package set
  # (linuxPackages.extend pkgs.kernelModules). Same layout as ./pkgs, but
  # called with the kernel set's scope (kernel, kernelModuleMakeFlags, ...).
  kernelModules =
    kself: _:
    lib.packagesFromDirectoryRecursive {
      inherit (kself) callPackage;
      newScope = extra: final.newScope (kself // extra);
      directory = ./pkgs-kernel;
    };
in
# Local packages replace nixpkgs' of the same name; local package sets (e.g.
# giantswarm) are merged into nixpkgs' set of that name, if any.
# Names come from the directory listing, not from localPackages: an overlay's
# attribute names must not depend on evaluating packages built from `final`
# (infinite recursion), and this also leaves out the scope's own functions
# (callPackage, newScope, overrideScope, ...).
lib.pipe (builtins.readDir ./pkgs) [
  (lib.filterAttrs (name: type: type == "directory" || lib.hasSuffix ".nix" name))
  (lib.mapAttrs' (
    name: _:
    let
      attr = lib.removeSuffix ".nix" name;
      pkg = localPackages.${attr};
    in
    lib.nameValuePair attr (if lib.isDerivation pkg then pkg else (prev.${attr} or { }) // pkg)
  ))
]
// {
  inherit kernelModules;
  hermes-agent = import ./overlays/hermes-agent.nix { inherit inputs final prev; };

  # devenv 2.4.0 builds its pinned Nix 2.35 fork via nixVersions.nixComponents_git,
  # which nixpkgs bumped to libgit2_2 (2.0.0) for Nix 2.36+. Keep libgit2 1.9.x.
  devenv = prev.devenv.override {
    nixVersions = prev.nixVersions // {
      nixComponents_git = prev.nixVersions.nixComponents_git.overrideScope (
        _: _: {
          inherit (prev) libgit2;
        }
      );
    };
  };
}
// lib.optionalAttrs prev.stdenv.hostPlatform.isLinux {
  # nixpkgs' proton-vpn sets pname = "proton-vpn" while the wheel metadata is
  # "proton-vpn-gtk-app", tripping pythonMetadataCheckPhase.
  proton-vpn = prev.proton-vpn.overridePythonAttrs {
    dontCheckPythonMetadata = true;
  };

  # Bundled roslz4 calls LZ4_compress_limitedOutput, removed in newer lz4.
  basalt-monado = prev.basalt-monado.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      substituteInPlace thirdparty/ros/ros_comm/utilities/roslz4/src/lz4s.c \
        --replace-fail LZ4_compress_limitedOutput LZ4_compress_default
    '';
  });
}
# pre-commit's test suite needs the source-built dotnet SDK on Darwin, which
# drags in a from-source swift toolchain (swift-collections fails to link:
# install_name_tool headerpad). The tests are the only consumer; skip them.
// lib.optionalAttrs prev.stdenv.hostPlatform.isDarwin {
  pre-commit = prev.pre-commit.overridePythonAttrs (old: {
    doCheck = false;
    dontUsePytestCheck = true; # the hook runs pytest regardless of doCheck
    env = removeAttrs (old.env or { }) [ "DOTNET_ROOT" ];
  });

  # zig2.c passes uintptr_t* to uint64_t* on aarch64-darwin (Clang error), and
  # stage3 declares an 8 GB maxrss bound that exceeds GitHub's 7.5 GB macOS runner.
  zig_0_16 = prev.zig_0_16.overrideAttrs (old: {
    env = (old.env or { }) // {
      NIX_CFLAGS_COMPILE = "${old.env.NIX_CFLAGS_COMPILE or ""} -Wno-incompatible-pointer-types";
    };
    cmakeFlags = (old.cmakeFlags or [ ]) ++ [
      (lib.cmakeFeature "ZIG_EXTRA_BUILD_ARGS" "--maxrss;8000000000")
    ];
  });

  # 1/508 unit tests (unit-geom-Envelope) fails on aarch64-darwin.
  geos = prev.geos.overrideAttrs { doCheck = false; };

  # 2 float-rounding tests in test_increx_byfloat_bounds fail on aarch64-darwin.
  pythonPackagesExtensions = (prev.pythonPackagesExtensions or [ ]) ++ [
    (_: pyprev: {
      fakeredis = pyprev.fakeredis.overridePythonAttrs { doCheck = false; };
    })
  ];
}
