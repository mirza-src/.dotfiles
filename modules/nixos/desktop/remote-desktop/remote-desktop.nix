# Remote desktops for the people listed in `users`: each gets their own
# session, separate from whoever sits at the machine (like Windows RDP).
#
# Listed users are created if they don't exist yet (normal user, no admin
# rights, no password: locked until `sudo passwd <name>`); anything else
# about them goes in the usual users.users.<name>.
#
# Desktops (each switchable); people pick one by where they connect:
#   cinnamon  X11 over xrdp, port 3389. Whole session under VirtualGL, so
#             3D renders on the GPU. Sound through PipeWire.
#   gnome     Wayland via GNOME Remote Login, port 3390. Only this needs
#             GDM: while it's on, GDM replaces dms-greeter as the login
#             screen (mango is still offered there).
# Plasma and mango can't be served: Plasma has no X11 session any more and
# GNOME's remote login only starts GNOME. For mango remotely there's
# Sunshine (services.sunshine).
#
# Ways in (each switchable):
#   tailnet    rdp://<host>.<tailnet>:3389 / :3390; the certificate is
#              Tailscale's, so clients trust it.
#   guacamole  Cinnamon in the browser: https://<host>.<tailnet>/desktop/
#              on the tailnet, https://<host>.<tailnet>:10000/ publicly
#              (Tailscale Funnel). Sign-in with the Linux password, or on
#              the tailnet by Tailscale account alone (`tailscaleLogin`);
#              see pkgs/remote-desktop-login.
#   gateway    Native RDP clients from anywhere through an RD Gateway
#              (rdpgw), public through Funnel: gateway <host>.<tailnet>:8443.
#              Plain RDP can't go through Funnel (it routes by TLS SNI, RDP
#              starts unencrypted); RDP inside the gateway's HTTPS can.
#              Logins: see gateway.enable; in practice it needs gateway.ntlm
#              and plain-text passwords, as clients don't do basic auth.
#
# Funnel needs the "funnel" node attribute in the tailnet policy
# (admin console > Access controls) for this machine.
#
# Priority: each listed user's slice gets CPU and I/O weights from
# `priority` (systemd default 100). They only matter under contention; idle
# capacity goes to whoever wants it. Nothing is ever paused. The GPU can't
# be weighted: GeForce drivers time-slice processes equally and VRAM can't
# be capped per user.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    attrNames
    concatStringsSep
    mapAttrs
    mapAttrsToList
    mkDefault
    mkEnableOption
    mkForce
    mkIf
    mkMerge
    mkOption
    optional
    optionals
    types
    ;

  cfg = config.services.remote-desktop;
  cinnamon = cfg.desktops.cinnamon;
  gnome = cfg.desktops.gnome;
  ts = config.services.tailscale;
  tailscale = lib.getExe config.services.tailscale.package;
  names = attrNames cfg.users;

  hostName = config.networking.hostName;
  fqdn = "${hostName}.${ts.tailnetDomain}";

  group = "remote-desktop"; # who may log in remotely
  tlsGroup = "remote-desktop-tls"; # who may read the certificate
  tlsDir = "/var/lib/remote-desktop/tls";
  secretsDir = "/etc/remote-desktop"; # hand-made, root-only files

  funnel = cfg.guacamole.enable || cfg.gateway.enable;

  # PAM: only the remote-desktop group, after pam_unix's account check.
  groupOnly = service: {
    order = config.security.pam.services.${service}.rules.account.unix.order + 10;
    control = "required";
    modulePath = "${config.security.pam.package}/lib/security/pam_succeed_if.so";
    args = [
      "user"
      "ingroup"
      group
    ];
  };

  # ── TLS: the machine's *.ts.net certificate from tailscaled ─────────
  renewCert = pkgs.writeShellScript "remote-desktop-tls" ''
    set -eu
    old=$(sha256sum ${tlsDir}/cert.pem 2>/dev/null || true)
    ${tailscale} cert --cert-file ${tlsDir}/cert.pem --key-file ${tlsDir}/key.pem ${fqdn}
    chgrp ${tlsGroup} ${tlsDir}/cert.pem ${tlsDir}/key.pem
    chmod 0640 ${tlsDir}/cert.pem ${tlsDir}/key.pem
    if [ "$old" != "$(sha256sum ${tlsDir}/cert.pem)" ]; then
      systemctl try-restart rdpgw.service gnome-remote-login-setup.service || true
    fi
  '';

  # ── Priority: runtime weights on user-<uid>.slice ───────────────────
  # At runtime, so users need no fixed uid. Gone on reboot; rerun on change.
  setPriorities = pkgs.writeShellScript "remote-desktop-priority" (
    concatStringsSep "\n" (
      mapAttrsToList (name: u: ''
        if uid=$(id -u ${name}); then
          systemctl set-property --runtime user-$uid.slice CPUWeight=${toString u.priority} IOWeight=${toString u.priority}
        fi
      '') cfg.users
    )
  );

  # ── Cinnamon over xrdp ───────────────────────────────────────────────
  # VGL_DISPLAY=egl: VirtualGL renders on the GPU through EGL, no second X
  # server. The whole session runs under it, compositor included.
  # Kept apart from a local session of the same user, which shares the
  # user's systemd manager, session bus and XDG_RUNTIME_DIR:
  # - own D-Bus session bus (dbus-run-session): cinnamon-session exports its
  #   whole environment to the user's systemd manager over the session bus,
  #   VirtualGL's LD_PRELOAD included, which the next local login (mango as
  #   a systemd unit) then inherited, breaking EGL apps. Also keeps D-Bus
  #   activation and hand-offs (file manager, ...) inside this session.
  # - X11 only, explicitly: the local Wayland socket (wayland-0) is in the
  #   same XDG_RUNTIME_DIR, and GTK tries Wayland first, connecting to it
  #   by default even with WAYLAND_DISPLAY unset.
  # - own gnome-keyring: one daemon serves one bus, and by default every
  #   `--start` hands off to whichever daemon holds $XDG_RUNTIME_DIR/keyring.
  #   A remote session's daemon there left the local bus without a Secret
  #   Service (apps hang on it); a local one left this bus without one. So
  #   this session starts its own at keyring-rdp on its bus, and
  #   GNOME_KEYRING_CONTROL (checked first) points the autostart and D-Bus
  #   activated `--start`s here. Both use the same keyring files; this one
  #   starts locked and asks for the password on first use.
  # Apps that hand off through their own socket or lock (Firefox per
  # profile, Zed, ...) still go to a copy already running locally.
  cinnamonSessionInner = pkgs.writeShellScript "xrdp-cinnamon-inner" ''
    ${config.security.wrapperDir}/gnome-keyring-daemon --start \
      --control-directory="$GNOME_KEYRING_CONTROL" --components=pkcs11,secrets >/dev/null
    exec ${
      if cinnamon.virtualgl then
        "${pkgs.virtualgl}/bin/vglrun -d egl ${pkgs.cinnamon}/bin/cinnamon-session-cinnamon"
      else
        "${pkgs.cinnamon}/bin/cinnamon-session-cinnamon2d"
    }
  '';
  cinnamonSession = pkgs.writeShellScript "xrdp-cinnamon" ''
    export XDG_SESSION_TYPE=x11 XDG_CURRENT_DESKTOP=X-Cinnamon XDG_SESSION_DESKTOP=cinnamon
    unset WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS
    export GDK_BACKEND=x11 QT_QPA_PLATFORM=xcb SDL_VIDEODRIVER=x11 \
      ELECTRON_OZONE_PLATFORM_HINT=x11 MOZ_ENABLE_WAYLAND=0
    export GNOME_KEYRING_CONTROL="$XDG_RUNTIME_DIR/keyring-rdp"
    exec ${pkgs.dbus}/bin/dbus-run-session -- ${cinnamonSessionInner}
  '';

  # ── Guacamole behind the login page (pkgs/remote-desktop-login) ──────
  loginDir = "/var/lib/remote-desktop/login"; # the auth-json key
  loginSocket = "/run/remote-desktop-login/http.sock";
  tokenDir = "/run/remote-desktop-tokens"; # one-time xrdp passwords

  # guacamole-auth-json: Guacamole accepts logins signed with a shared key.
  # Pinned to the packaged client's version (1.6.0).
  guacamoleAuthJson =
    let
      version = "1.6.0";
    in
    pkgs.runCommand "guacamole-auth-json-${version}"
      {
        src = pkgs.fetchurl {
          url = "mirror://apache/guacamole/${version}/binary/guacamole-auth-json-${version}.tar.gz";
          hash = "sha256-Sds2Xg1xWXDXhWP62mX0PHb5CO7Q0mcl1LmLBbPfsOk=";
        };
      }
      ''
        mkdir -p $out
        tar xzf $src --strip-components=1 -C $out guacamole-auth-json-${version}/guacamole-auth-json-${version}.jar
      '';

  makeLoginKey = pkgs.writeShellScript "remote-desktop-login-key" ''
    set -eu
    umask 077
    if [ ! -s ${loginDir}/key ]; then
      ${pkgs.openssl}/bin/openssl rand -hex 16 > ${loginDir}/key
    fi
    echo "JSON_SECRET_KEY=$(cat ${loginDir}/key)" > ${loginDir}/guacamole.env
  '';

  loginConfig = pkgs.writeText "remote-desktop-login.json" (
    builtins.toJSON {
      title = config.host.displayName or hostName;
      keyFile = "${loginDir}/key";
      inherit tokenDir;
      socket = loginSocket;
      socketGroup = config.services.caddy.group;
      tailscaledSocket = "/run/tailscale/tailscaled.sock";
      pamService = "remote-desktop-login";
      guacamolePath = "/guacamole/";
      users = mapAttrs (_: u: { inherit (u) tailscaleLogin; }) cfg.users;
      connections.Cinnamon = {
        hostname = "127.0.0.1";
        port = toString cinnamon.port;
        security = "any";
        ignore-cert = "true";
        resize-method = "display-update";
        # No enable-audio-input: FreeRDP only loads plugins from its own
        # install path, so guacd's (guacai, guac-common-svc) never load, and
        # a missing guacai fails the connection. Also no sound, drives or
        # printing in the browser.
      };
    }
  );

  # xrdp-sesman's PAM: accept a token from the login page once, within 2 minutes.
  # pam_exec passes the typed password on stdin, NUL-terminated.
  tokenCheck = pkgs.writeShellScript "remote-desktop-token-check" ''
    [ "$PAM_TYPE" = auth ] || exit 1
    case "$PAM_USER" in "" | */* | .*) exit 1 ;; esac
    f=${tokenDir}/$PAM_USER
    [ -f "$f" ] || exit 1
    IFS= read -r -d "" given || true
    if [ -z "$(${pkgs.findutils}/bin/find "$f" -mmin -2)" ]; then
      ${pkgs.coreutils}/bin/rm -f "$f"
      exit 1
    fi
    expected=$(${pkgs.coreutils}/bin/cat "$f")
    [ -n "$expected" ] && [ "$given" = "$expected" ] || exit 1
    ${pkgs.coreutils}/bin/rm -f "$f"
  '';

  # ── rdpgw ────────────────────────────────────────────────────────────
  gatewayHosts = lib.concatMap (
    port:
    map (h: "${h}:${toString port}") [
      "localhost"
      "127.0.0.1"
      hostName
      fqdn
    ]
  ) (optional cinnamon.enable cinnamon.port ++ optional gnome.enable gnome.port);

  rdpgwConfig = (pkgs.formats.yaml { }).generate "rdpgw.yaml" {
    Server = {
      GatewayAddress = "${fqdn}:${toString cfg.gateway.publicPort}";
      BindAddress = "127.0.0.1";
      Port = cfg.gateway.port;
      # Funnel passes the TLS through (--tcp), rdpgw terminates it.
      Tls = "enable";
      CertFile = "${tlsDir}/cert.pem";
      KeyFile = "${tlsDir}/key.pem";
      Hosts = gatewayHosts;
      # The client's requested host is used, once it's in Hosts.
      HostSelection = "unsigned";
      Authentication = [ "local" ] ++ optional cfg.gateway.ntlm "ntlm";
      AuthSocket = "/run/rdpgw-auth/auth.sock";
      BasicAuthTimeout = 5;
      SessionStore = "cookie";
    };
    Caps = {
      TokenAuth = false;
      IdleTimeout = 0;
      EnableClipboard = true;
      EnableDrive = true;
      EnablePrinter = true;
    };
    Security.VerifyClientIp = false;
  };

  # ── GNOME Remote Login (system mode) ─────────────────────────────────
  grdctl = "${pkgs.gnome-remote-desktop}/bin/grdctl --system";
  grdDir = "/var/lib/gnome-remote-desktop";
  gnomeSetup = pkgs.writeShellScript "gnome-remote-login-setup" ''
    set -eu
    install -m 0640 -o gnome-remote-desktop -g gnome-remote-desktop ${tlsDir}/cert.pem ${grdDir}/tls.crt
    install -m 0600 -o gnome-remote-desktop -g gnome-remote-desktop ${tlsDir}/key.pem ${grdDir}/tls.key
    ${grdctl} rdp set-tls-cert ${grdDir}/tls.crt
    ${grdctl} rdp set-tls-key ${grdDir}/tls.key
    ${grdctl} rdp set-port ${toString gnome.port}
    ${grdctl} rdp set-credentials ${
      lib.escapeShellArgs [
        gnome.connectCredentials.username
        gnome.connectCredentials.password
      ]
    }
    ${grdctl} rdp enable
  '';
in
{
  options.services.remote-desktop = {
    enable = mkEnableOption "remote desktops for the listed users";

    users = mkOption {
      default = { };
      description = ''
        Who may log in remotely, and their share of CPU and I/O under
        contention. Missing users are created (see the top of this file).
      '';
      type = types.attrsOf (
        types.submodule {
          options = {
            priority = mkOption {
              type = types.ints.between 1 10000;
              default = 100;
              description = "CPUWeight and IOWeight of the user's slice (systemd default 100).";
            };
            tailscaleLogin = mkOption {
              type = types.nullOr types.str;
              default = null;
              example = "someone@github";
              description = ''
                Tailscale account (`tailscale whois`'s login name) that signs
                in as this user without a password, in the browser on the
                tailnet (guacamole).
              '';
            };
          };
        }
      );
    };

    desktops.cinnamon = {
      enable = mkEnableOption "Cinnamon (X11) over xrdp" // {
        default = true;
      };
      port = mkOption {
        type = types.port;
        default = 3389;
      };
      virtualgl = mkOption {
        type = types.bool;
        default = true;
        description = "Run Cinnamon under VirtualGL (GPU). Off: Cinnamon's software-rendered 2D session.";
      };
    };

    desktops.gnome = {
      enable = mkEnableOption "GNOME (Wayland) via GNOME Remote Login; switches the login screen to GDM";
      port = mkOption {
        type = types.port;
        default = 3390;
      };
      connectCredentials = mkOption {
        type = types.submodule {
          options = {
            username = mkOption { type = types.str; };
            password = mkOption { type = types.str; };
          };
        };
        default = {
          username = "gnome";
          password = "gnome";
        };
        description = ''
          GNOME asks every connection for one shared login before its login
          screen, where people then use their own account. Not a secret
          here: the port is tailnet-only and the gateway already checked the
          Linux password, so it's public in the store.
        '';
      };
    };

    guacamole = {
      enable = mkEnableOption "Cinnamon in the browser (Guacamole), on the tailnet and public through Tailscale Funnel";
      port = mkOption {
        type = types.port;
        default = 8090; # 8080 is Open WebUI
        description = "Tomcat's port (not opened in the firewall).";
      };
      funnelSitePort = mkOption {
        type = types.port;
        default = 8091;
        description = "Caddy's localhost-only site that Funnel forwards to (login page and Guacamole only).";
      };
      publicPort = mkOption {
        type = types.enum [
          443
          8443
          10000
        ];
        default = 10000;
        description = "Funnel port (443 is Caddy's on the tailnet).";
      };
    };

    gateway = {
      enable = mkEnableOption ''
        an RD Gateway (rdpgw) for native RDP clients, public through Tailscale
        Funnel. Its own logins are the Linux passwords (PAM, listed users
        only), but that is HTTP basic auth, which hardly any client speaks:
        FreeRDP and everything built on it (Remmina, Thincast) only do
        NTLM/Kerberos or tokens for a gateway, and mstsc only NTLM/Kerberos.
        In practice the gateway is only usable with `ntlm`, and its separate,
        plain-text passwords
      '';
      ntlm = mkEnableOption ''
        NTLM gateway logins too, which the usual clients need (FreeRDP,
        Remmina, Thincast, mstsc): rdpgw-auth reads plain-text
        "Users: [{Username, Password}]" from ${secretsDir}/rdpgw-ntlm.yaml
        (root-only, written by hand). NTLM can't check Linux password hashes,
        so these are separate passwords kept in clear; better not the Linux
        ones. Clients then log in twice (gateway, then desktop) unless both
        are the same
      '';
      port = mkOption {
        type = types.port;
        default = 3443;
        description = "rdpgw's port on localhost.";
      };
      publicPort = mkOption {
        type = types.enum [
          443
          8443
          10000
        ];
        default = 8443;
        description = "Funnel port (443 is Caddy's on the tailnet).";
      };
    };
  };

  config = mkIf cfg.enable (mkMerge [
    {
      assertions = [
        {
          assertion = ts.enable && ts.tailnetDomain != null;
          message = "services.remote-desktop needs services.tailscale with a tailnetDomain (for its certificate).";
        }
        {
          assertion = cinnamon.enable || gnome.enable;
          message = "services.remote-desktop: enable at least one of desktops.cinnamon, desktops.gnome.";
        }
        {
          assertion =
            !(cfg.guacamole.enable && cfg.gateway.enable) || cfg.guacamole.publicPort != cfg.gateway.publicPort;
          message = "services.remote-desktop: guacamole and gateway need different Funnel ports.";
        }
        {
          assertion = !cfg.guacamole.enable || cinnamon.enable;
          message = "services.remote-desktop.guacamole serves Cinnamon; enable desktops.cinnamon.";
        }
      ];

      # Restrictive defaults for listed users that aren't defined elsewhere:
      # a normal account, no extra rights, no password (locked until set).
      # The GPU's DRM nodes are needed by VirtualGL and GNOME's renderer.
      users.users = lib.genAttrs names (_: {
        isNormalUser = mkDefault true;
        extraGroups = [
          "video"
          "render"
        ];
      });
      users.groups.${group}.members = names;
      users.groups.${tlsGroup} = { };

      systemd.services.remote-desktop-priority = {
        description = "CPU and I/O weights of the remote desktop users";
        wantedBy = [ "multi-user.target" ];
        before = [ "systemd-user-sessions.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = setPriorities;
        };
      };

      systemd.tmpfiles.rules = [
        "d /var/lib/remote-desktop 0755 root root -"
        "d ${tlsDir} 0750 root ${tlsGroup} -"
        "d ${secretsDir} 0700 root root -"
      ];

      systemd.services.remote-desktop-tls = {
        description = "Tailscale certificate for the remote desktops";
        wants = [ "tailscaled.service" ];
        after = [ "tailscaled.service" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = renewCert;
          # tailscaled may not be logged in yet at boot.
          Restart = "on-failure";
          RestartSec = 30;
        };
      };
      systemd.timers.remote-desktop-tls = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "daily";
          Persistent = true;
          RandomizedDelaySec = "1h";
        };
      };

      # Native RDP on the tailnet only.
      networking.firewall.interfaces.tailscale0.allowedTCPPorts =
        optional cinnamon.enable cinnamon.port ++ optional gnome.enable gnome.port;
    }

    # ── Cinnamon over xrdp ─────────────────────────────────────────────
    (mkIf cinnamon.enable {
      services.xserver.desktopManager.cinnamon.enable = true;
      # Cinnamon's defaults that would reach the local mango session too.
      services.gnome.gcr-ssh-agent.enable = false; # would take SSH_AUTH_SOCK
      services.touchegg.enable = false;

      # Sound: xrdp's own module is PulseAudio-only; on PipeWire the
      # PipeWire module (autostarted in xrdp sessions only).
      environment.systemPackages = [
        pkgs.virtualgl
      ]
      ++ optional config.services.pipewire.enable pkgs.pipewire-module-xrdp;
      services.xrdp.audio.enable = !config.services.pipewire.enable;

      services.xrdp = {
        enable = true;
        inherit (cinnamon) port;
        defaultWindowManager = "${cinnamonSession}";
        sslCert = "${tlsDir}/cert.pem";
        sslKey = "${tlsDir}/key.pem";
        # Only the remote-desktop group, never root.
        extraConfDirCommands = ''
          sed -i \
            -e 's/^TerminalServerUsers=.*/TerminalServerUsers=${group}/' \
            -e 's/^AlwaysGroupCheck=.*/AlwaysGroupCheck=true/' \
            -e 's/^AllowRootLogin=.*/AllowRootLogin=false/' \
            $out/sesman.ini
        '';
      };
      users.users.xrdp.extraGroups = [ tlsGroup ];
      # csd-color registers xrdp's virtual monitor with colord at login;
      # remote sessions aren't "local active", so polkit wanted an admin
      # password for it (asking for the wheel user's, whoever logged in).
      security.polkit.extraConfig = ''
        polkit.addRule(function(action, subject) {
          if (action.id.indexOf("org.freedesktop.color-manager.") == 0 &&
              subject.isInGroup("${group}")) {
            return polkit.Result.YES;
          }
        });
      '';
      systemd.services.xrdp = {
        wants = [ "remote-desktop-tls.service" ];
        after = [ "remote-desktop-tls.service" ];
      };
    })

    # ── GNOME Remote Login: the only part that needs GDM ───────────────
    (mkIf gnome.enable {
      services.displayManager.gdm.enable = true;
      programs.dms-greeter.enable = mkForce false;
      services.desktopManager.gnome.enable = true;
      services.gnome.gnome-remote-desktop.enable = true;
      services.gnome.gcr-ssh-agent.enable = false;
      systemd.services.gnome-remote-desktop.wantedBy = [ "graphical.target" ];

      systemd.services.gnome-remote-login-setup = {
        description = "Configure GNOME Remote Login";
        wants = [ "remote-desktop-tls.service" ];
        after = [
          "remote-desktop-tls.service"
          "gnome-remote-desktop.service"
        ];
        wantedBy = [ "graphical.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = gnomeSetup;
        };
      };
    })

    # ── Guacamole behind the login page ────────────────────────────────
    (mkIf cfg.guacamole.enable {
      services.guacamole-server = {
        enable = true;
        # guacd set up FreeRDP's GDI in PreConnect; since FreeRDP 3.31 the
        # cache it needs only exists later, so every browser session crashed.
        # Upstream's fix (GUACAMOLE-2328, after nixpkgs' 2026-08-16 snapshot);
        # drop once nixpkgs has it.
        package = pkgs.guacamole-server.overrideAttrs (old: {
          patches = (old.patches or [ ]) ++ [ ../../../../patches/guacamole-server-gdi-post-connect.patch ];
        });
      };
      services.guacamole-client = {
        enable = true;
        settings = {
          guacd-hostname = "127.0.0.1";
          guacd-port = config.services.guacamole-server.port;
          # json-secret-key comes from JSON_SECRET_KEY (not in the store).
          enable-environment-properties = true;
        };
      };
      environment.etc."guacamole/extensions/guacamole-auth-json.jar".source =
        "${guacamoleAuthJson}/guacamole-auth-json-1.6.0.jar";
      services.tomcat.port = cfg.guacamole.port;
      systemd.services.tomcat = {
        requires = [ "remote-desktop-login-key.service" ];
        after = [ "remote-desktop-login-key.service" ];
        serviceConfig.EnvironmentFile = "${loginDir}/guacamole.env";
      };

      systemd.tmpfiles.rules = [
        "d ${loginDir} 0700 root root -"
        "d ${tokenDir} 0700 root root -"
      ];

      systemd.services.remote-desktop-login-key = {
        description = "Key between the remote desktop login page and Guacamole";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = makeLoginKey;
        };
      };

      systemd.services.remote-desktop-login = {
        description = "Remote desktop login page (Guacamole)";
        wantedBy = [ "multi-user.target" ];
        requires = [ "remote-desktop-login-key.service" ];
        after = [
          "remote-desktop-login-key.service"
          "tailscaled.service"
        ];
        serviceConfig = {
          ExecStart = "${lib.getExe pkgs.remote-desktop-login} ${loginConfig}";
          RuntimeDirectory = "remote-desktop-login";
          RuntimeDirectoryMode = "0755"; # the socket itself is root:caddy 0660
          Restart = "on-failure";
        };
      };

      # Linux passwords, remote-desktop group only.
      security.pam.services.remote-desktop-login.rules.account.remoteDesktopGroup =
        groupOnly "remote-desktop-login";
      # xrdp takes the login page's one-time token in place of the password.
      security.pam.services.xrdp-sesman.rules.auth.remoteDesktopToken = {
        order = config.security.pam.services.xrdp-sesman.rules.auth.unix.order - 10;
        control = "sufficient";
        modulePath = "${config.security.pam.package}/lib/security/pam_exec.so";
        args = [
          "expose_authtok"
          "quiet"
          "${tokenCheck}"
        ];
      };

      # Tailnet: on the main site, where the peer address is the client's
      # and may identify it (X-Remote-Tailnet). Public: a localhost-only
      # site with just the login page and Guacamole, which Funnel forwards
      # to; never a Tailscale identity there.
      services.reverse-proxy = {
        enable = true;
        routes."/guacamole" = {
          to = "127.0.0.1:${toString cfg.guacamole.port}";
          strip = false;
        };
        extraConfig = ''
          redir /desktop /desktop/
          handle_path /desktop/* {
            reverse_proxy unix/${loginSocket} {
              header_up X-Remote-Client {remote_host}
              header_up X-Remote-Tailnet 1
            }
          }
        '';
        extraSites = ''

          # Tailscale Funnel (modules/nixos/remote-desktop).
          http://:${toString cfg.guacamole.funnelSitePort} {
            bind 127.0.0.1
            redir / /desktop/
            redir /desktop /desktop/
            redir /guacamole /guacamole/
            handle_path /desktop/* {
              reverse_proxy unix/${loginSocket} {
                header_up X-Remote-Client {http.request.header.X-Forwarded-For}
                header_up -X-Remote-Tailnet
              }
            }
            handle /guacamole/* {
              reverse_proxy 127.0.0.1:${toString cfg.guacamole.port}
            }
            handle {
              respond "Not found" 404
            }
          }
        '';
      };
    })

    # ── RD Gateway ─────────────────────────────────────────────────────
    (mkIf cfg.gateway.enable {
      users.users.rdpgw = {
        isSystemUser = true;
        group = "rdpgw";
        extraGroups = [ tlsGroup ];
      };
      users.groups.rdpgw = { };

      # Linux passwords, remote-desktop group only.
      security.pam.services.rdpgw.rules.account.remoteDesktopGroup = groupOnly "rdpgw";

      # Checks passwords for rdpgw (needs root for PAM); its socket is
      # group rdpgw and only rdpgw's group may connect.
      systemd.services.rdpgw-auth = {
        description = "rdpgw authentication helper";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Group = "rdpgw";
          RuntimeDirectory = "rdpgw-auth";
          RuntimeDirectoryMode = "0750";
          Restart = "on-failure";
        };
        script = ''
          exec ${pkgs.rdpgw}/bin/auth \
            -n rdpgw \
            -s /run/rdpgw-auth/auth.sock \
            -c ${
              if cfg.gateway.ntlm then "${secretsDir}/rdpgw-ntlm.yaml" else "/run/rdpgw-auth/no-ntlm-users.yaml"
            } \
            --allow-gid "$(${pkgs.getent}/bin/getent group rdpgw | cut -d: -f3)"
        '';
      };

      systemd.services.rdpgw = {
        description = "RD Gateway (rdpgw)";
        wantedBy = [ "multi-user.target" ];
        requires = [ "rdpgw-auth.service" ];
        wants = [ "remote-desktop-tls.service" ];
        after = [
          "rdpgw-auth.service"
          "remote-desktop-tls.service"
        ];
        serviceConfig = {
          ExecStart = "${pkgs.rdpgw}/bin/rdpgw -c ${rdpgwConfig}";
          User = "rdpgw";
          Group = "rdpgw";
          StateDirectory = "rdpgw";
          WorkingDirectory = "/var/lib/rdpgw";
          Restart = "on-failure";
          NoNewPrivileges = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
        };
      };
    })

    # ── Tailscale Funnel: the public ways in ───────────────────────────
    (mkIf funnel {
      systemd.services.remote-desktop-funnel = {
        description = "Tailscale Funnel for the remote desktops";
        wants = [ "tailscaled.service" ];
        after = [ "tailscaled.service" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          # `tailscale funnel` blocks until Funnel is enabled on the tailnet;
          # fail and retry instead of hanging a switch forever.
          TimeoutStartSec = 60;
          Restart = "on-failure";
          RestartSec = 30;
          ExecStart =
            optionals cfg.guacamole.enable [
              "${tailscale} funnel --bg --https=${toString cfg.guacamole.publicPort} http://127.0.0.1:${toString cfg.guacamole.funnelSitePort}"
            ]
            ++ optionals cfg.gateway.enable [
              "${tailscale} funnel --bg --tcp=${toString cfg.gateway.publicPort} tcp://127.0.0.1:${toString cfg.gateway.port}"
            ];
          ExecStop =
            optionals cfg.guacamole.enable [
              "-${tailscale} funnel --https=${toString cfg.guacamole.publicPort} off"
            ]
            ++ optionals cfg.gateway.enable [
              "-${tailscale} funnel --tcp=${toString cfg.gateway.publicPort} off"
            ];
        };
      };
    })
  ]);
}
