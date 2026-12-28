# Centralized Hermes Agent package with local patches and bundled plugins
# exposed via HERMES_BUNDLED_PLUGINS ($out/share/hermes-agent/plugins).
{
  inputs,
  final,
  prev,
}:
let
  inherit (prev) lib;
  inherit (prev.stdenv.hostPlatform) system;

  # Work around NousResearch/hermes-agent's nix/pm-packages.nix unconditionally
  # patching patchelf for a 0.19.2 regression (NixOS/patchelf#672), which fails
  # to apply on any other version (e.g. 0.15.2 or 0.19.3 where it is already fixed).
  hermesPmPackages =
    let
      patchelfSafe =
        if prev.stdenv.hostPlatform.isLinux && prev.patchelf.version != "0.19.2" then
          prev.patchelf // { overrideAttrs = _: prev.patchelf; }
        else
          prev.patchelf;
    in
    lib.filterAttrs (_: lib.isDerivation) (
      prev.callPackage "${inputs.hermes-agent}/nix/pm-packages.nix" {
        patchelf = patchelfSafe;
      }
    );

  # Patch smart_router_ui so _load_router_modules() also finds smart_router
  # inside HERMES_BUNDLED_PLUGINS (or adjacent to itself in the bundled tree).
  smartRouterUiPkg = prev.runCommand "hermes-smart-router-ui-bundled"
    {
      nativeBuildInputs = [ prev.python3 ];
    }
    ''
      cp -r ${inputs.hermes-smart-router.packages.${system}.smart-router-ui} "$out"
      chmod -R u+w "$out"
      python3 - "$out/__init__.py" <<'PY'
      import sys
      from pathlib import Path

      path = Path(sys.argv[1])
      src = path.read_text(encoding="utf-8")
      old = "\n".join([
          '    candidates = [',
          '        hermes_plugins / "model-providers" / "smart_router",',
          '        hermes_plugins / "nix-managed-smart-router",',
          '        hermes_plugins / "smart_router",',
          '    ]',
      ])
      new = "\n".join([
          old,
          '    bundled_dir = os.environ.get("HERMES_BUNDLED_PLUGINS")',
          '    if bundled_dir:',
          '        candidates.append(Path(bundled_dir) / "model-providers" / "smart_router")',
          '    candidates.append(Path(__file__).resolve().parent.parent / "model-providers" / "smart_router")',
      ])
      assert "import os" in src, "expected import os not found in smart_router_ui/__init__.py"
      assert old in src, "expected candidates block not found in smart_router_ui/__init__.py"
      path.write_text(src.replace(old, new, 1), encoding="utf-8")
      PY
    '';

  # Merge upstream bundled plugins with our custom plugins into a single
  # read-only directory referenced by $out/share/hermes-agent/plugins.
  mergedBundledPlugins = prev.runCommand "hermes-bundled-plugins" { } ''
    mkdir -p "$out"
    cp -r "${inputs.hermes-agent}/plugins/." "$out/"
    chmod -R u+w "$out"
    find "$out" -name "__pycache__" -type d -exec rm -rf {} +

    ln -sfn "${inputs.agy-openai.packages.${system}.hermes-plugin}" \
      "$out/model-providers/agy_openai"
    ln -sfn "${final.hermes-plugins.openrouter-free-guard}" \
      "$out/model-providers/openrouter_free_guard"
    ln -sfn "${inputs.hermes-smart-router.packages.${system}.smart-router}" \
      "$out/model-providers/smart_router"
    ln -sfn "${final.hermes-plugins.hermes-mobile-voice}" \
      "$out/hermes-mobile-voice"
    ln -sfn "${smartRouterUiPkg}" \
      "$out/smart_router_ui"
  '';

  # Work around NousResearch/hermes-agent's nix/pnpm-deps-hash matching Linux
  # while fetchPnpmDeps on aarch64-darwin produces a different hash, and pass
  # the bundled wheel version so plugin `requires_hermes` gates work.
  hermesBase = inputs.hermes-agent.packages.${system}.default.override (prevArgs: {
    version = (builtins.fromTOML (builtins.readFile "${inputs.hermes-agent}/pyproject.toml")).project.version;
    pmPackages = hermesPmPackages;
    callPackage =
      fn: args:
      let
        isLibNix = (builtins.isPath fn || builtins.isString fn) && baseNameOf (toString fn) == "lib.nix";
        isPythonNix =
          (builtins.isPath fn || builtins.isString fn) && baseNameOf (toString fn) == "python.nix";
        realFetchPnpmDeps = prevArgs.callPackage ({ fetchPnpmDeps }: fetchPnpmDeps) { };
        wrappedFetchPnpmDeps =
          pnpmArgs:
          realFetchPnpmDeps (
            if
              (pnpmArgs.pname or "") == "hermes-agent"
              && (pnpmArgs.hash or "") == "sha256-kY6Z5MxqrLBwlTFSdiA9gZ/HkaIBtPbsV5JJJLXBgAM="
            then
              pnpmArgs // { hash = "sha256-6J+Tag4XzdXUjmBY8ygQQmidTLYntgLZbpq0AwRJzfI="; }
            else
              pnpmArgs
          );
        wrappedPyprojectNix =
          let
            origPyproject = args.pyproject-nix;
          in
          origPyproject
          // {
            build = origPyproject.build // {
              packages = lib.mirrorFunctionArgs origPyproject.build.packages (
                pkgArgs:
                let
                  pkgSet = origPyproject.build.packages pkgArgs;
                in
                pkgSet
                // {
                  overrideScope =
                    ext:
                    (pkgSet.overrideScope ext).overrideScope (
                      _final: pPrev: {
                        hermes-agent = pPrev.hermes-agent.overrideAttrs (old: {
                          patches = (old.patches or [ ]) ++ [
                            ../patches/hermes-served-model-backend.patch
                            ../patches/hermes-config-include.patch
                            ../patches/hermes-provider-catalog-fixes.patch
                          ];
                        });
                      }
                    );
                }
              );
            };
          };
        res = prevArgs.callPackage fn (
          args
          // lib.optionalAttrs (prev.stdenv.hostPlatform.isDarwin && isLibNix) {
            fetchPnpmDeps = wrappedFetchPnpmDeps;
          }
          // lib.optionalAttrs isPythonNix { pyproject-nix = wrappedPyprojectNix; }
        );
      in
      if isLibNix then
        res
        // {
          buildPnpmPackage =
            pArgs:
            (res.buildPnpmPackage pArgs).overrideAttrs (old: {
              patches =
                (old.patches or [ ])
                ++
                  lib.optionals
                    (builtins.elem (pArgs.pname or "") [
                      "hermes-desktop-renderer"
                      "hermes-webapp"
                    ])
                    [
                      ../patches/hermes-served-model-desktop.patch
                    ];
            });
        }
      else
        res;
  });
in
hermesBase.overrideAttrs (old: {
  postInstall = (old.postInstall or "") + ''
    rm -rf "$out/share/hermes-agent/plugins"
    mkdir -p "$out/share/hermes-agent"
    ln -sfn ${mergedBundledPlugins} "$out/share/hermes-agent/plugins"
  '';
})
