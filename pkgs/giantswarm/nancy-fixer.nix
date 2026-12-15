{
  fetchFromGitHub,
  buildGoModule,
  ...
}:
buildGoModule (finalAttrs: {
  pname = "nancy-fixer";
  version = "0.12.3";

  src = fetchFromGitHub {
    owner = "giantswarm";
    repo = finalAttrs.pname;
    rev = "v${finalAttrs.version}";
    hash = "sha256-97GtbJzwoflK0AsdyuzsZaB8+ZUQ+khzHwIt3nXdVM0=";
  };

  vendorHash = "sha256-2DuTjFAaQY0n5iltgT2VX3q8A8A1bmbfB8Yu/QxOvSM=";
})
