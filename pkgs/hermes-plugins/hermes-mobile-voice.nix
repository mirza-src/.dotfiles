{
  fetchFromGitHub,
  stdenvNoCC,
  ...
}:
stdenvNoCC.mkDerivation {
  pname = "hermes-mobile-voice";
  version = "0.1.0";

  src = fetchFromGitHub {
    owner = "sergo565456";
    repo = "hermes-mobile-voice";
    rev = "2ae9c474f697c7ba27b7f6dea3f1b77ebb0d0e15";
    hash = "sha256-oq8UtrpPh3e/3vi6qUGFZBGoUtK76WxKEdJfJrzL79g=";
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
