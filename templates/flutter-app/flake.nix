{
  description = "Cross-platform Flutter app with devenv.sh (flake.nix format) + Android SDK/NDK + Linux desktop toolchain";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    devenv = {
      url = "github:cachix/devenv";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # HACK: To allow pure evaluation
    devenv-root = {
      url = "file+file:///dev/null";
      flake = false;
    };
  };

  outputs =
    {
      nixpkgs,
      devenv,
      ...
    }@inputs:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = nixpkgs.lib.genAttrs systems;
      pkgsFor = forAllSystems (
        system:
        import nixpkgs {
          inherit system;
          config = {
            allowUnfree = true;
            android_sdk.accept_license = true;
          };
        }
      );
    in
    {
      devShells = forAllSystems (
        system:
        let
          pkgs = pkgsFor.${system};
        in
        {
          default = devenv.lib.mkShell {
            inherit inputs pkgs;
            modules = [
              {
                # HACK: To allow pure evaluation
                devenv.root =
                  let
                    devenvRootFileContent = builtins.readFile inputs.devenv-root.outPath;
                  in
                  pkgs.lib.mkIf (devenvRootFileContent != "") devenvRootFileContent;
              }
              (
                { config, ... }:
                {
                  android = {
                    enable = true;
                    flutter.enable = true;
                    platforms.version = [
                      "34"
                      "35"
                      "36"
                    ];
                    buildTools.version = [
                      "36.0.0"
                      "35.0.0"
                      "34.0.0"
                    ];
                    emulator.enable = false;
                    systemImages.enable = false;
                    googleAPIs.enable = false;
                    googleTVAddOns.enable = false;
                  };

                  env.ANDROID_SDK_ROOT = config.env.ANDROID_HOME;

                  packages = with pkgs; [
                    gnumake
                    python3
                    gawk
                    clang
                    cmake
                    ninja
                    pkg-config
                    gtk3
                  ];

                  scripts = {
                    bootstrap.exec = ''
                      set -euo pipefail
                      raw_name="''${APP_NAME:-$(basename "$PWD")}"
                      app_name="$(printf '%s' "$raw_name" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9_]+/_/g; s/^_+//; s/_+$//')"
                      if [ -z "$app_name" ]; then
                        echo "error: could not determine APP_NAME" >&2
                        exit 1
                      fi
                      case "$app_name" in
                        [0-9]*) app_name="app_$app_name" ;;
                      esac

                      org="''${ORG:-dev.mirza}"

                      flutter create --org "$org" --project-name "$app_name" .

                      python3 - <<'PY'
                      from pathlib import Path
                      import sys

                      gradle_path = Path("android/app/build.gradle.kts")
                      if not gradle_path.exists():
                          print(f"note: {gradle_path} not found, skipping release signing patch")
                          sys.exit(0)

                      content = gradle_path.read_text()
                      if "ANDROID_KEYSTORE_PATH" in content:
                          print(f"note: {gradle_path} already patched for release signing")
                          sys.exit(0)

                      signing_block = """    signingConfigs {
                              create("release") {
                                  val keystorePath = System.getenv("ANDROID_KEYSTORE_PATH")
                                  if (!keystorePath.isNullOrBlank()) {
                                      storeFile = file(keystorePath)
                                      storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
                                      keyAlias = System.getenv("ANDROID_KEY_ALIAS")
                                      keyPassword = System.getenv("ANDROID_KEY_PASSWORD")
                                  }
                              }
                          }

                      """

                      if "    buildTypes {" not in content:
                          print(f"warning: could not find 'buildTypes' block in {gradle_path}", file=sys.stderr)
                          sys.exit(0)

                      debug_signing_line = 'signingConfig = signingConfigs.getByName("debug")'
                      release_signing_expr = """val releaseSigning = signingConfigs.getByName("release")
                                  signingConfig = if (releaseSigning.storeFile?.exists() == true) {
                                      releaseSigning
                                  } else {
                                      signingConfigs.getByName("debug")
                                  }"""

                      if debug_signing_line not in content:
                          print(f"warning: could not find debug signing line in {gradle_path}", file=sys.stderr)
                          sys.exit(0)

                      updated = content.replace("    buildTypes {", signing_block + "    buildTypes {", 1)
                      updated = updated.replace(debug_signing_line, release_signing_expr, 1)
                      gradle_path.write_text(updated)
                      print(f"patched {gradle_path} with optional ANDROID_KEYSTORE_* release signing")
                      PY
                    '';

                    apk.exec = ''
                      set -euo pipefail
                      if [ ! -f pubspec.yaml ]; then
                        echo "error: pubspec.yaml not found. Run 'bootstrap' first." >&2
                        exit 1
                      fi
                      app_name="$(awk '/^name:[[:space:]]*/ { print $2; exit }' pubspec.yaml)"
                      if [ -z "$app_name" ]; then
                        echo "error: could not read app name from pubspec.yaml" >&2
                        exit 1
                      fi
                      flutter pub get
                      flutter build apk --release
                      mkdir -p dist
                      cp build/app/outputs/flutter-apk/app-release.apk "dist/''${app_name}.apk"
                      ls -lh "dist/''${app_name}.apk"
                    '';

                    install.exec = ''
                      set -euo pipefail
                      if [ ! -f pubspec.yaml ]; then
                        echo "error: pubspec.yaml not found. Run 'bootstrap' first." >&2
                        exit 1
                      fi
                      app_name="$(awk '/^name:[[:space:]]*/ { print $2; exit }' pubspec.yaml)"
                      if [ -z "$app_name" ]; then
                        echo "error: could not read app name from pubspec.yaml" >&2
                        exit 1
                      fi
                      if [ "''${SKIP_BUILD:-}" != "1" ] || [ ! -f "dist/''${app_name}.apk" ]; then
                        apk
                      fi
                      adb install -r "dist/''${app_name}.apk"
                    '';

                    test.exec = ''
                      set -euo pipefail
                      flutter pub get
                      flutter analyze
                      flutter test
                    '';

                    dev.exec = ''
                      set -euo pipefail
                      flutter run "$@"
                    '';

                    linux.exec = ''
                      set -euo pipefail
                      flutter pub get
                      flutter build linux --release
                    '';
                  };
                }
              )
            ];
          };
        }
      );
    };
}
