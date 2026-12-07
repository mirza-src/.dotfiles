{
  fetchzip,
  stdenv,
  ...
}:
stdenv.mkDerivation (finalAttrs: {
  pname = "obsidian-shiki-plugin";
  version = "0.8.1";
  phases = [
    "installPhase"
    "fixupPhase"
  ];

  src = fetchzip {
    url = "https://github.com/mProjectsCode/${finalAttrs.pname}/releases/download/${finalAttrs.version}/shiki-highlighter-${finalAttrs.version}.zip";
    hash = "sha256-Iyy0iH30cGFfoDcTKCuO8jOAG550dMfbl3Foe9yrHcY=";
  };

  installPhase = ''
    mkdir -p $out
    cp -r $src/* $out/
  '';
})
