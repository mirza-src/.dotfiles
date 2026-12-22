# Flutter App Template (`devenv.lib.mkShell`)

Cross-platform Flutter starter using `devenv.sh` in `flake.nix` format (matching `templates/devenv`) with the Android SDK/NDK, Flutter, and Linux desktop toolchain wired up automatically.

## Bootstrap a New App

```bash
mkdir my_app && cd my_app
nix flake init -t ~/.dotfiles#flutter-app
git init && git add -A
direnv allow        # optional: auto-loads the devenv shell via .envrc
make bootstrap      # optional: APP_NAME=my_app ORG=dev.mirza make bootstrap
```

`bootstrap` runs `flutter create` and idempotently patches `android/app/build.gradle.kts` to support optional release signing via environment variables (falling back to the debug key when unset).

## Daily Workflow

Inside `direnv` / `nix develop`, you can call the devenv scripts directly (`apk`, `install`, `test`, `dev`, `linux`, `bootstrap`) or use `make` from any shell:

| Command | Inside shell | Outside shell | What it does |
|---|---|---|---|
| `make apk` | `apk` | `nix develop ... -c apk` | Builds signed release APK at `dist/<app>.apk` |
| `make install` | `env install` | `nix develop ... -c install` | Builds APK (skip with `SKIP_BUILD=1`) and installs via `adb install -r` |
| `make test` | `env test` | `nix develop ... -c test` | Runs `flutter pub get`, `flutter analyze`, and `flutter test` |
| `make dev` | `dev` | `nix develop ... -c dev` | Runs `flutter run` |
| `make linux` | `linux` | `nix develop ... -c linux` | Builds Linux desktop release bundle |
| `make clean` | — | — | Removes `build/` and `dist/` |

## Optional Release Signing

Set these environment variables to sign release APKs with your own keystore instead of the debug key:

- `ANDROID_KEYSTORE_PATH`
- `ANDROID_KEYSTORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`

## Notes

- `devenv`'s Android integration syncs `android/local.properties` automatically on shell entry and sets `ANDROID_USER_HOME=$PWD/.android` (both are gitignored).
- Outside `direnv`, `Makefile` writes `$(CURDIR)` to `.devenv/root` and passes `--override-input devenv-root` so pure flake evaluation stays clean.
