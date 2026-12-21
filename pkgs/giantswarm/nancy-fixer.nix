{
  fetchFromGitHub,
  buildGoModule,
  ...
}:
buildGoModule (finalAttrs: {
  pname = "nancy-fixer";
  version = "0.12.4";

  src = fetchFromGitHub {
    owner = "giantswarm";
    repo = finalAttrs.pname;
    rev = "v${finalAttrs.version}";
    hash = "sha256-15n0jRzvdprYG6+HUKVUlyz48pRm1MvvuORBauDGBdA=";
  };

  vendorHash = "sha256-coZo0Xu3ulblLk6pVZmCdqddNJCgeHwv86bKR4ZtP3E=";
})
