{
  lib,
  stdenvNoCC,
}:
stdenvNoCC.mkDerivation {
  pname = "hermes-openrouter-free-guard";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./__init__.py
      ./plugin.yaml
    ];
  };

  dontBuild = true;
  dontFixup = true;

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    cp -r . "$out/"
    runHook postInstall
  '';
}
