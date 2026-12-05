{
  lib,
  buildGoModule,
  ...
}:
buildGoModule {
  pname = "steam-library-sync";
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
    description = "Register Steam libraries and queue missing games for download";
    mainProgram = "steam-library-sync";
    platforms = lib.platforms.linux;
  };
}
