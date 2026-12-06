{
  lib,
  buildGoModule,
  ...
}:
buildGoModule {
  pname = "psvr2-launcher";
  version = "1.0";
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./go.mod
      ./main.go
    ];
  };
  vendorHash = null;

  meta = {
    description = "Start VR (SteamVR or wayvr on Monado) from a PS VR2 Sense controller";
    mainProgram = "psvr2-launcher";
    platforms = lib.platforms.linux;
  };
}
