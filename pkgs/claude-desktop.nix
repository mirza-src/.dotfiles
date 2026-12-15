# Official Claude Desktop (Linux beta) from Anthropic's signed apt repository.
# Non-redistributable unfree binary: `license = lib.licenses.unfree` keeps
# cachix-sync from uploading it to the public binary cache.
{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  dpkg,
  makeShellWrapper,
  wrapGAppsHook3,
  alsa-lib,
  at-spi2-atk,
  at-spi2-core,
  atk,
  bubblewrap,
  cairo,
  cups,
  dbus,
  expat,
  glib,
  gsettings-desktop-schemas,
  gtk3,
  libGL,
  libayatana-appindicator,
  libcap_ng,
  libdrm,
  libgbm,
  libnotify,
  libpulseaudio,
  libseccomp,
  libsecret,
  libx11,
  libxcb,
  libxcomposite,
  libxdamage,
  libxext,
  libxfixes,
  libxkbcommon,
  libxrandr,
  libxtst,
  nspr,
  nss,
  pango,
  pipewire,
  socat,
  systemdLibs,
  util-linux,
  xdg-utils,
}:
let
  version = "19.9903.1";

  sources = {
    x86_64-linux = {
      arch = "amd64";
      sha256 = "8b615bee7356063648abccaf8e8213bfd0bea095f57fb25415d0ab207a333ae3";
    };
    aarch64-linux = {
      arch = "arm64";
      sha256 = "7bf6ae490c122f41d1ee5a7af7d4c035e87c44eebe346baab8e19bc2153194c0";
    };
  };

  source =
    sources.${stdenv.hostPlatform.system}
      or (throw "Unsupported system: ${stdenv.hostPlatform.system}");
in
stdenv.mkDerivation {
  pname = "claude-desktop";
  inherit version;

  src = fetchurl {
    url = "https://downloads.claude.ai/claude-desktop/apt/stable/pool/main/c/claude-desktop/claude-desktop_${version}_${source.arch}.deb";
    inherit (source) sha256;
  };

  __structuredAttrs = true;
  strictDeps = true;

  nativeBuildInputs = [
    autoPatchelfHook
    dpkg
    makeShellWrapper
    wrapGAppsHook3
  ];

  buildInputs = [
    alsa-lib
    at-spi2-atk
    at-spi2-core
    atk
    cairo
    cups
    dbus
    expat
    glib
    gsettings-desktop-schemas
    gtk3
    libcap_ng
    libdrm
    libgbm
    libseccomp
    libx11
    libxcb
    libxcomposite
    libxdamage
    libxext
    libxfixes
    libxkbcommon
    libxrandr
    libxtst
    nspr
    nss
    pango
    pipewire
    stdenv.cc.cc.lib
    systemdLibs
    util-linux
  ];

  # Loaded via dlopen() by Electron/Chromium, so autoPatchelfHook misses them.
  runtimeDependencies = map lib.getLib [
    libayatana-appindicator
    libnotify
    libpulseaudio
    libsecret
    pipewire
  ];

  appendRunpaths = [ "${lib.getLib libGL}/lib" ];

  # The wrapper is created in postFixup to append Wayland/Ozone flags.
  dontWrapGApps = true;

  unpackPhase = ''
    runHook preUnpack
    dpkg-deb --fsys-tarfile $src | tar --no-same-permissions -xf -
    runHook postUnpack
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p $out/lib $out/share $out/bin
    cp -a usr/lib/claude-desktop $out/lib/claude-desktop
    chmod 0755 $out/lib/claude-desktop/chrome-sandbox

    cp -a usr/share/applications $out/share/
    cp -a usr/share/icons $out/share/
    cp -a usr/share/pixmaps $out/share/
    install -Dm644 usr/lib/claude-desktop/resources/linux-mime/com.anthropic.Claude.xml \
      $out/share/mime/packages/com.anthropic.Claude.xml

    runHook postInstall
  '';

  postFixup = ''
    makeShellWrapper $out/lib/claude-desktop/claude-desktop $out/bin/claude-desktop \
      "''${gappsWrapperArgs[@]}" \
      --suffix PATH : ${
        lib.makeBinPath [
          bubblewrap
          socat
          xdg-utils
        ]
      } \
      --add-flags "\''${NIXOS_OZONE_WL:+\''${WAYLAND_DISPLAY:+--ozone-platform-hint=auto --enable-features=WaylandWindowDecorations}}"
  '';

  meta = {
    description = "Desktop application for Claude and Claude Code";
    homepage = "https://claude.ai/download";
    license = lib.licenses.unfree;
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    platforms = lib.attrNames sources;
    mainProgram = "claude-desktop";
  };
}
