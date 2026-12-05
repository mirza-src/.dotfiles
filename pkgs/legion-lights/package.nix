{
  lib,
  buildGoModule,
  ...
}:
buildGoModule {
  pname = "legion-lights";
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
    description = "Switch the Legion Tower 7i case lighting on and off";
    mainProgram = "legion-lights";
    platforms = lib.platforms.linux;
  };
}
