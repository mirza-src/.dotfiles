{
  lib,
  buildGoModule,
  pam,
  ...
}:
buildGoModule {
  pname = "remote-desktop-login";
  version = "1.0";
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./go.mod
      ./go.sum
      ./main.go
    ];
  };
  vendorHash = "sha256-4FB9M7rYQhE2hPv3QZtGSwOr6mD2K40vC1SFtsSeHMc=";

  buildInputs = [ pam ];

  meta = {
    description = "Login page in front of Guacamole for the remote desktops";
    mainProgram = "remote-desktop-login";
    platforms = lib.platforms.linux;
  };
}
