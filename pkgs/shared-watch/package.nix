{
  lib,
  buildGoModule,
  ...
}:
buildGoModule {
  pname = "shared-watch";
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
    description = "Hand every file written on the volumes shared with Windows to one owner";
    mainProgram = "shared-watch";
    platforms = lib.platforms.linux;
  };
}
