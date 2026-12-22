# The default desktop: mango (managed by uwsm) + DankMaterialShell, with
# dms-greeter as the display manager and DMS plugins installed system-wide.
#
# Users get it by default. A user who brings their own shell/compositor sets
# `services.desktop.useDefault = false` in home-manager, which masks the DMS
# user service for them (modules/home-manager/desktop.nix). Host DMS and mango
# config is set here and in the host (services.desktop.dms, .monitors), personal
# config (settings.json, plugin_settings.json, mango/config.conf) in each
# user's home-manager, loaded on top.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  cfg = config.services.desktop;
  system = pkgs.stdenv.hostPlatform.system;
  # The workspace switcher's app icons load at 1x and get upscaled on HiDPI
  # outputs (blurry); request them at the output's DPR like the dock/launcher
  # do. The QML is copied in postInstall, so patch the installed tree.
  # Bar configs are also loaded over the default bar and saved sparse, so a
  # one-widget tweak doesn't dump every bar field into settings.json.
  dmsPackage = inputs.dank-material-shell.packages.${system}.dms-shell.overrideAttrs (old: {
    postInstall = (old.postInstall or "") + ''
      patch -d $out/share/quickshell/dms -p1 < ${../../../patches/dms-workspace-icons-hidpi.patch}
      patch -d $out/share/quickshell/dms -p1 < ${../../../patches/dms-bar-config-defaults.patch}
      # Brightness follows the backlight of the lit panel (live display mux:
      # amdgpu_bl1 goes dark while the dGPU drives the panel via nvidia_0).
      patch -d $out/share/quickshell/dms -p1 < ${../../../patches/dms-brightness-follow-mux.patch}
      # Keep Awake with "stay awake with the lid closed" doesn't lock on lid
      # close (upstream locks, since the blocked suspend would have).
      patch -d $out/share/quickshell/dms -p1 < ${../../../patches/dms-no-lock-on-lid-keep-awake.patch}
      # With displayNameMode "model", mango monitor rules match make/model/serial
      # instead of the connector, as DMS already does for niri and Hyprland.
      patch -d $out/share/quickshell/dms -p1 < ${../../../patches/dms-mango-outputs-by-model.patch}
      # The bar's battery widget drops the system battery without one
      # (desktops), like the rest of DMS's battery UI; upstream shows a plug
      # icon. Peripheral batteries still show.
      patch -d $out/share/quickshell/dms -p1 < ${../../../patches/dms-battery-widget-needs-battery.patch}
      # Host defaults in /etc/xdg/dms, deep-merged under the user's settings
      # (services.desktop.dms).
      patch -d $out/share/quickshell/dms -p1 < ${../../../patches/dms-system-settings.patch}
      # Store dockPins in settings.json instead of session.json so pinned dock
      # apps can be tracked in dotfiles alongside dockConfigs.
      patch -d $out/share/quickshell/dms -p1 < ${../../../patches/dms-dock-pins-in-settings.patch}
      # Allow pinning a DMS instance to a specific PipeWire sink via DMS_AUDIO_SINK
      # without changing the global default sink.
      patch -d $out/share/quickshell/dms -p1 < ${../../../patches/dms-audio-sink-override.patch}
    '';
    # AudioService.qml shells out to `pactl` for card profile switching, sink
    # port listing, and mono audio, so keep pulseaudio in DMS's own closure.
    postFixup = (old.postFixup or "") + ''
      wrapProgram $out/bin/dms --suffix PATH : ${lib.makeBinPath [ pkgs.pulseaudio ]}
    '';
  });
  dmsPlugins = inputs.dms-plugin-registry.packages.${system};

  # DMS runs Qt with the gtk3 platform theme, so any file dialog a plugin
  # opens (e.g. AirDrop "Send file") is GTK's chooser in the shell process.
  # Without its GSettings schemas GLib aborts and takes DMS down with it.
  gsettingsSchemas = pkgs.runCommand "dms-gsettings-schemas" { nativeBuildInputs = [ pkgs.glib ]; } ''
    mkdir -p $out
    cp ${pkgs.glib.getSchemaPath pkgs.gtk3}/*.xml $out/
    cp ${pkgs.glib.getSchemaPath pkgs.gsettings-desktop-schemas}/*.xml $out/
    glib-compile-schemas $out
  '';

  dmsSettings = (pkgs.formats.json { }).generate "dms-settings.json" cfg.dms.settings;
  dmsPluginSettings =
    (pkgs.formats.json { }).generate "dms-plugin-settings.json"
      cfg.dms.pluginSettings;

  # The installed autostart entry `name`, with mango added to its NotShowIn
  # (Hidden, i.e. absent, when nothing installs it).
  notInMango = name: {
    source = pkgs.runCommand "${name}.desktop" { } ''
      src=${config.system.path}/etc/xdg/autostart/${name}.desktop
      if [ ! -e $src ]; then
        printf '[Desktop Entry]\nHidden=true\n' > $out
      elif grep -q '^NotShowIn=' $src; then
        sed '/^NotShowIn=/s/;*$/;mango;/' $src > $out
      else
        sed '/^\[Desktop Entry\]/a NotShowIn=mango;' $src > $out
      fi
    '';
  };
in
{
  imports = [
    inputs.mangowm.nixosModules.mango
    inputs.dank-greeter.nixosModules.default
    inputs.dank-material-shell.nixosModules.dank-material-shell
    inputs.dms-plugin-registry.nixosModules.default
    inputs.cast-helper.nixosModules.default
  ];

  options.services.desktop = {
    enable = lib.mkEnableOption "the default desktop (mango + DankMaterialShell + dms-greeter)";

    monitors = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            match = lib.mkOption {
              type = lib.types.attrsOf lib.types.str;
              example = {
                make = "LG Electronics";
                model = "LG ULTRAFINE";
              };
              description = ''
                How mango finds the monitor: `make`, `model`, `serial` (as
                `wlr-randr` shows them) or a `name` regex. Make/model hold on
                any port; `name` is for connectors that never change (eDP).
              '';
            };
            settings = lib.mkOption {
              type = lib.types.attrsOf (
                lib.types.oneOf [
                  lib.types.int
                  lib.types.float
                  lib.types.str
                ]
              );
              default = { };
              example = {
                width = 3840;
                height = 2160;
                refresh = "144.05";
                x = 0;
                y = 0;
                scale = 2;
              };
              description = "Further monitor_rule fields; without x/y mango places the monitor itself.";
            };
          };
        }
      );
      default = { };
      description = ''
        This machine's monitor layout, in the system mango config
        (/etc/mango/config.conf) that every mango loads first, the greeter's
        included. A user's own changes (DMS's Displays settings,
        ~/.config/mango/dms/outputs.conf) come later and win.
      '';
    };

    extraMangoConfig = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = ''
        Extra lines appended to the system mango config (/etc/mango/config.conf)
        after generated `monitor_rule=` entries (used e.g. by tv-session.nix).
      '';
    };

    dms = {
      settings = lib.mkOption {
        inherit (pkgs.formats.json { }) type;
        default = { };
        example = {
          batteryChargeLimit = 80;
        };
        description = ''
          This machine's DMS settings (/etc/xdg/dms/settings.json), deep-merged
          under each user's ~/.config/dms/settings.json
          (patches/dms-system-settings.patch). A user's changes win and are all
          DMS writes to their file.
        '';
      };
      pluginSettings = lib.mkOption {
        inherit (pkgs.formats.json { }) type;
        default = { };
        example = {
          rogControl.chassis = "Platinum White";
        };
        description = ''
          This machine's DMS plugin settings (/etc/xdg/dms/plugin_settings.json),
          like `settings` but under ~/.config/dms/plugin_settings.json. Every
          plugin installed here is enabled by default.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    # ── Compositor, session and display manager ──────────────────────
    programs.mango.enable = true;
    # mango from the mangowm flake input (the pinned nightly, with the scenefx
    # it pins) rather than nixpkgs' older package, plus `global_tags`: tags
    # shared by all monitors, each living on one, focus and pointer follow
    # (patches/mango-global-tags.patch; off unless the config sets it).
    # mkBefore: hosts that rebuild mango on top (gpu/dynamic-mux.nix) start
    # from this one. The uwsm session and programs.mango use the same build.
    nixpkgs.overlays = lib.mkBefore [
      (final: _prev: {
        mango =
          (final.callPackage "${inputs.mangowm}/nix" {
            scenefx = inputs.mangowm.inputs.scenefx.packages.${system}.default;
          }).overrideAttrs
            (old: {
              patches =
                (old.patches or [ ])
                ++ [
                  ../../../patches/mango-global-tags.patch
                  # Last matching monitor_rule wins (host defaults, then user
                  # overrides); make/model/serial match space-padded EDID values.
                  ../../../patches/mango-monitor-rules.patch
                  # /etc/mango/config.conf loads first, then the user's (or -C)
                  # config on top, instead of only as a fallback.
                  ../../../patches/mango-system-config.patch
                  # Explicit unbind/unbinds directive to remove earlier key
                  # bindings in sourced override files while keeping upstream
                  # conflict detection intact.
                  ../../../patches/mango-unbind.patch
                ]
                ++ lib.optionals cfg.tvSession.enable [
                  # `isolated:1` monitor_rule: keep desk cursor, global tags,
                  # focus, and normal windows off the TV monitor while allowing
                  # explicit window_rule placement.
                  ../../../patches/mango-isolated-monitor.patch
                  # `lease:1` monitor_rule: offer the output for DRM leasing via
                  # wp_drm_lease_v1 instead of adding it to the desktop, and guard
                  # VT-switch binds when running sessionless on a leased fd.
                  ../../../patches/mango-monitor-lease.patch
                  # Skip dbus/systemd activation env updates and stopping
                  # graphical-session.target when MANGO_NO_ACTIVATION_ENV is set.
                  ../../../patches/mango-no-activation-env.patch
                ];
            });
      })
    ];
    programs.mango.package = pkgs.mango;
    programs.uwsm = {
      enable = true;
      waylandCompositors.mango = {
        prettyName = "Mango";
        comment = "Mango Compositor managed by UWSM";
        binPath = "${pkgs.mango}/bin/mango";
      };
    };
    environment.sessionVariables.UWSM_SILENT_START = "1";

    programs.dms-greeter = {
      enable = true;
      compositor.name = lib.mkDefault "mango";
      # The greeter runs its own mango (as the greeter user, without
      # ~/.config/mango); this is its config, over the system one.
      compositor.customConfig = lib.mkIf (config.programs.dms-greeter.compositor.name == "mango") ''
        cursor_size=24
        cursor_theme=Adwaita
      '';
    };

    # System mango config, loaded before each user's (mango-system-config.patch):
    # the host's monitor layout (services.desktop.monitors), by make/model.
    environment.etc."mango/config.conf".text =
      lib.concatLines (
        lib.mapAttrsToList (
          label: monitor:
          "# ${label}\nmonitor_rule="
          + lib.concatStringsSep "," (
            lib.mapAttrsToList (k: v: "${k}:${toString v}") (monitor.match // monitor.settings)
          )
        ) cfg.monitors
      )
      + lib.optionalString (cfg.extraMangoConfig != "") ("\n" + cfg.extraMangoConfig);
    # mango starts mango-session.target (-> graphical-session.target) itself,
    # so the greeter's session started the shell too. uwsm already provides
    # graphical-session.target for logins, so mask it.
    systemd.user.units."mango-session.target".enable = false;

    security.polkit.enable = true;
    security.pam.services.login.enableGnomeKeyring = true;
    security.pam.services.greetd.enableGnomeKeyring = true;
    # DMS lock screen: uses /etc/pam.d/dankshell when it exists (else `login`),
    # so lock-screen auth (e.g. Gaze face unlock) can differ from TTY login.
    # No fprintd here: DMS runs fingerprint as its own separate PAM prompt.
    security.pam.services.dankshell.fprintAuth = false;

    # ── Portals: screen sharing ──────────────────────────────────────
    xdg.portal = {
      xdgOpenUsePortal = true;
      # Screen-share picker via the DMS screencastPicker plugin.
      wlr.settings.screencast = {
        chooser_type = "dmenu"; # only mode that offers windows as well as monitors
        chooser_cmd = "${dmsPlugins.screencastPicker}/bin/screencast-picker";
      };
    };
    # Picker talks to DMS over IPC and grabs window thumbnails with grim.
    systemd.user.services.xdg-desktop-portal-wlr.path = [
      pkgs.grim
      dmsPackage
    ];

    # ── Shell: DankMaterialShell ─────────────────────────────────────
    programs.dank-material-shell = {
      enable = true;
      package = dmsPackage;
      systemd = {
        enable = true; # user service, bound to graphical-session.target
        restartIfChanged = true;
      };
      # Installed to /etc/xdg/quickshell/dms-plugins and enabled by default
      # (services.desktop.dms.pluginSettings); a user can turn one off in their
      # ~/.config/dms/plugin_settings.json. Plugin code comes from
      # dms-plugin-registry unless src is overridden (mkForce: the registry
      # module sets src at the same priority).
      plugins = {
        screencastPicker.enable = true;
        rogControl = {
          # asusctl: platform profile, Aura RGB, charge limit.
          enable = config.services.asusd.enable;
          # Patched bar pill: with "Show platform profile in bar" on (default),
          # show only the performance-profile icon (no keyboard icon or
          # brightness bars), and use the pointing-hand cursor like other
          # widgets (its scroll MouseArea covered the pill with the default arrow).
          src = lib.mkForce (
            dmsPlugins.rogControl.overrideAttrs (old: {
              postPatch = (old.postPatch or "") + ''
                substituteInPlace RogControlWidget.qml \
                  --replace-fail 'name: svc.available ? "keyboard" : "keyboard_off"' \
                                 'visible: !(svc.showProfileInBar && svc.hasPlatform); name: svc.available ? "keyboard" : "keyboard_off"' \
                  --replace-fail 'model: Math.max(0, svc.kbSupportedBrightness.length - 1)' \
                                 'model: (svc.showProfileInBar && svc.hasPlatform) ? 0 : Math.max(0, svc.kbSupportedBrightness.length - 1)' \
                  --replace-fail 'acceptedButtons: Qt.NoButton' \
                                 'acceptedButtons: Qt.NoButton; cursorShape: Qt.PointingHandCursor'
              '';
            })
          );
        };
        emojiLauncher.enable = true;
        gitmojiLauncher.enable = true;
        quickCapture.enable = true; # screenshots, recordings, OCR, QR scan
        dankKDEConnect.enable = true; # Phone Connect (programs.kdeconnect below)
        aiOverviewControl.enable = true; # Claude limits
        dmsThemeSync.enable = true; # apply DMS theme to GTK/Qt/KDE/fontconfig
        cast.enable = true; # backend via services.cast-helper below
        dankTranslate.enable = true;
        nixPackageRunner.enable = true;
        dmsAirDrop = {
          enable = true; # omdrop + omdrop-owl from pkgs/
          # The backend runs as a bare `python3` from the shell's PATH, and
          # there is none outside devenv. Stdlib only; workers it spawns reuse
          # sys.executable.
          src = lib.mkForce (
            dmsPlugins.dmsAirDrop.overrideAttrs (old: {
              postPatch = (old.postPatch or "") + ''
                substituteInPlace AirDropController.qml \
                  --replace-fail '["python3", helper, command]' '["${lib.getExe pkgs.python3}", helper, command]'
              '';
            })
          );
        };
      };
    };
    systemd.user.services.dms.environment.GSETTINGS_SCHEMA_DIR = "${gsettingsSchemas}";

    # Host DMS settings (services.desktop.dms). DMS reads them at start, so a
    # change restarts it.
    environment.etc."xdg/dms/settings.json".source = dmsSettings;
    environment.etc."xdg/dms/plugin_settings.json".source = dmsPluginSettings;
    systemd.user.services.dms.restartTriggers = [
      dmsSettings
      dmsPluginSettings
    ];
    services.xserver.enable = lib.mkDefault true;

    # Shared monitor presets; hosts override positions (e.g. zephyrus places
    # lg-ultrafine to the left of its internal panel) or add their own.
    services.desktop.monitors = {
      lg-ultrafine = {
        match = {
          make = lib.mkDefault "LG Electronics";
          model = lib.mkDefault "LG ULTRAFINE";
        };
        settings = {
          width = lib.mkDefault 3840;
          height = lib.mkDefault 2160;
          refresh = lib.mkDefault "144.05";
          x = lib.mkDefault 0;
          y = lib.mkDefault 0;
          scale = lib.mkDefault 2;
        };
      };
      tcl-tv = {
        match = {
          make = lib.mkDefault "TCL Corporation";
          model = lib.mkDefault "Beyond TV";
        };
        settings = {
          width = lib.mkDefault 3840;
          height = lib.mkDefault 2160;
          refresh = lib.mkDefault 60;
          scale = lib.mkDefault 2;
        };
      };
    };

    services.desktop.dms = {
      settings = {
        # mango monitor rules (services.desktop.monitors) match by model.
        displayNameMode = "model";
        launchPrefix = "app2unit";
        cursorSettings.theme = "Adwaita"; # the greeter's (size 24 is the default)
      };
      pluginSettings = lib.mkMerge [
        (lib.mapAttrs (_: _: { enabled = lib.mkDefault true; }) (
          lib.filterAttrs (_: plugin: plugin.enable) config.programs.dank-material-shell.plugins
        ))
        {
          aiOverviewControl = {
            providerSelection = lib.mkDefault "claude,antigravity,copilot";
            pillShowNames = lib.mkDefault false;
          };
          cast = {
            pillOnlyWhileCasting = lib.mkDefault true;
          };
          gitmojiLauncher = {
            noTrigger = lib.mkDefault true;
          };
        }
      ];
    };
    # The DMS NixOS module defaults power-profiles-daemon on; with TLP its
    # `pd` option provides the same D-Bus interface, and the two conflict.
    services.power-profiles-daemon.enable = lib.mkIf config.services.tlp.enable false;

    environment.systemPackages = with pkgs; [
      app2unit # DMS launchPrefix (services.desktop.dms.settings)
      xwayland-satellite
      wl-clipboard
      cliphist

      # DMS plugin dependencies
      translate-shell # dankTranslate
      tesseract # quickCapture
      gpu-screen-recorder # quickCapture
      wf-recorder # quickCapture
      imagemagick # quickCapture
      img2pdf # quickCapture
      zbar # quickCapture
      ffmpeg # quickCapture
      libsecret # aiOverviewControl (secret-tool)
      sqlite # aiOverviewControl
      omdrop-owl # dmsAirDrop radio helper; installs its polkit action
      # dmsAirDrop: only omdrop's link handler desktop entry + MIME type (not
      # its helper scripts, which would land on PATH)
      (runCommand "omdrop-link-handler" { } ''
        mkdir -p $out/share/applications $out/share/mime/packages
        ln -s ${omdrop}/share/applications/netmojo.omdrop-links.desktop $out/share/applications/
        ln -s ${omdrop}/share/mime/packages/netmojo.omdrop-webloc.xml $out/share/mime/packages/
      '')
      peripheral-config # keyboard/mouse configurator apps (see Peripherals)
      # Bitwarden's "unlock with system authentication" polkit action. The app
      # comes from home-manager, whose profile polkit never reads; Bitwarden's
      # own fallback (pkexec-writing it to /usr/share) can't work on NixOS.
      (runCommand "bitwarden-polkit-policy" { } ''
        install -Dm644 -t $out/share/polkit-1/actions \
          ${bitwarden-desktop}/share/polkit-1/actions/com.bitwarden.Bitwarden.policy
      '')
    ];

    # Tray applets other modules install (Cinnamon for xrdp, printing):
    # DMS covers them in mango. Same-named entries in /etc/xdg shadow the
    # package's, as /etc/xdg comes first in XDG_CONFIG_DIRS.
    environment.etc."xdg/autostart/blueman.desktop" = notInMango "blueman";
    environment.etc."xdg/autostart/nm-applet.desktop" = notInMango "nm-applet";
    environment.etc."xdg/autostart/print-applet.desktop" = notInMango "print-applet";

    # ── Plugin backends that need the system ─────────────────────────
    # Phone Connect: KDE Connect daemon, opens TCP/UDP 1714-1764.
    programs.kdeconnect.enable = true;

    # Cast: installs cast-helper + doubletake, opens TCP 47830 and AirPlay 47840-47849.
    services.cast-helper = {
      enable = true;
      airPlayEnable = true;
    };

    # AirDrop (omdrop + OWL). The radio helper needs root; upstream's polkit
    # action lets the active local session pkexec exactly that helper.
    systemd.tmpfiles.rules = [
      # Hardcoded in the plugin (scripts/backend.py) and omdrop (bin/omdrop)
      "L+ /usr/lib/omdrop - - - - ${pkgs.omdrop-owl}/lib/omdrop"
    ];
    networking.networkmanager.unmanaged = [
      "interface-name:awdl0"
      "interface-name:mon0"
      "interface-name:awdlibss0"
    ];
    networking.firewall.interfaces.awdl0.allowedTCPPorts = [ 8771 ]; # omdrop receiver

    # ── Peripherals ──────────────────────────────────────────────────
    # QMK/VIA keyboards (NuPhy) and Keychron devices configurable from the
    # browser on any desk: udev access, plus desktop apps for VIA and
    # Keychron Launcher (pkgs/peripheral-config, in systemPackages above).
    hardware.keyboard.qmk.enable = true;
  };
}
