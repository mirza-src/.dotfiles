{
  fetchFromGitHub,
  stdenvNoCC,
  ...
}:
stdenvNoCC.mkDerivation {
  pname = "claude-subscription-directsdk";
  version = "0.5.10";

  src = fetchFromGitHub {
    owner = "NousResearch";
    repo = "hermes-official-plugins";
    rev = "4ee5f2e99f354acd93753763439c268fa40af808";
    hash = "sha256-5Z3M3J7+ezgDi/l+SCDN5kHE24X4MlECI+jsx3omR4U=";
  };

  dontBuild = true;
  dontFixup = true;

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    cp -r claude-subscription-directsdk/. "$out/"
    runHook postInstall
  '';
}
