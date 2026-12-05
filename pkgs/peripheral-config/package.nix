# Desktop apps for the peripherals' own web configurators: VIA (NuPhy and
# other QMK/VIA keyboards) and Keychron Launcher (Keychron M6 8K mouse).
# Settings made there live on the device itself, so they follow it to any OS.
#
# Both need WebHID, which Firefox lacks: each opens as an app window of
# ungoogled-chromium, in a profile of its own (not a browser for anything
# else). VIA gets the definitions in ./via-definitions through a small
# extension (./inject.js), so boards VIA doesn't ship need no manual upload.
#
# Adding a board VIA lacks: compile its v3 JSON with @the-via/reader's
# keyboardDefinitionV3ToVIADefinitionV3 (what VIA's Design tab does on
# upload) and drop the output in ./via-definitions.
# nuphy-air75-v2.json: from github.com/SRGBmods/QMK-Binaries,
# VIA_JSON/nuphy/stock/source/NuPhy Air75 V2 via3.json.
{
  lib,
  symlinkJoin,
  runCommand,
  writeShellApplication,
  makeDesktopItem,
  jq,
  ungoogled-chromium,
  ...
}:
let
  viaExtension =
    runCommand "via-definitions-extension"
      {
        nativeBuildInputs = [ jq ];
        manifest = builtins.toJSON {
          manifest_version = 3;
          name = "VIA extra definitions";
          version = "1";
          content_scripts = [
            {
              matches = [ "https://usevia.app/*" ];
              js = [ "inject.js" ];
              run_at = "document_start";
              world = "MAIN";
            }
          ];
        };
        passAsFile = [ "manifest" ];
      }
      ''
        mkdir $out
        cp $manifestPath $out/manifest.json
        definitions=$(jq -sc 'map({(.vendorProductId | tostring): .}) | add' ${./via-definitions}/*.json)
        substitute ${./inject.js} $out/inject.js --replace-fail @DEFINITIONS@ "$definitions"
      '';

  app =
    {
      name,
      desktopName,
      comment,
      icon,
      url,
      extraFlags ? [ ],
    }:
    let
      launcher = writeShellApplication {
        inherit name;
        text = ''
          profile="''${XDG_DATA_HOME:-$HOME/.local/share}/peripheral-config/${name}"
          mkdir -p "$profile"
          exec ${lib.getExe ungoogled-chromium} \
            --user-data-dir="$profile" \
            --no-first-run --no-default-browser-check \
            --ozone-platform-hint=auto \
            ${lib.escapeShellArgs extraFlags} \
            --app=${lib.escapeShellArg url} "$@"
        '';
      };
      desktopItem = makeDesktopItem {
        inherit
          name
          desktopName
          comment
          icon
          ;
        exec = name;
        categories = [
          "Settings"
          "HardwareSettings"
        ];
      };
    in
    symlinkJoin {
      inherit name;
      paths = [
        launcher
        desktopItem
      ];
    };
in
symlinkJoin {
  name = "peripheral-config";
  paths = [
    (app {
      name = "via-configurator";
      desktopName = "Keyboard Configurator (VIA)";
      comment = "Keymap, macros and lighting of QMK/VIA keyboards (NuPhy Air75 V2)";
      icon = "input-keyboard";
      url = "https://usevia.app/";
      extraFlags = [
        "--load-extension=${viaExtension}"
        # Chromium 137+ ignores --load-extension unless this is disabled
        "--disable-features=DisableLoadExtensionCommandLineSwitch"
      ];
    })
    (app {
      name = "keychron-launcher";
      desktopName = "Mouse Configurator (Keychron Launcher)";
      comment = "DPI, polling rate, buttons and lighting of Keychron devices (M6 8K)";
      icon = "input-mouse";
      url = "https://launcher.keychron.com/";
    })
  ];
  meta = {
    description = "Desktop apps for the keyboard and mouse web configurators";
    platforms = lib.platforms.linux;
  };
}
