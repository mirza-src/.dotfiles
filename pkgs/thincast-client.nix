# Thincast Remote Desktop Client: FreeRDP-based RDP client with a proper UI
# (free for private use; no redistribution: unfree, so cachix-sync skips it).
# Thincast publishes no versioned Linux files, only Flathub/Snap; the
# Flathub manifest (github.com/flathub/com.thincast.client) fetches a
# tarball by content hash from Thincast's artifact store, and the macOS
# .pkg is in the same store. Bump: version and the hashes from that
# manifest (Linux) and from the sha256 of
# thincast.com/software/download/tcc/latest/macos/universal (macOS).
{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  libsForQt5,
  cpio,
  xar,
  cups,
  glib,
  gnutls,
  gst_all_1,
  icu77,
  libgcrypt,
  libopus,
  libpulseaudio,
  nspr,
  nss,
  openssl,
  systemdLibs,
  libX11,
  libxcb,
  wayland,
  zlib,
}:
let
  version = "1.1.776";

  artifact =
    sha256:
    fetchurl {
      name = "thincast-client-${version}-${builtins.substring 0 8 sha256}";
      url = "https://thincast.com/software/download/artifact/by-hash/${sha256}";
      inherit sha256;
    };

  srcs = {
    x86_64-linux = artifact "a48af7d63493f9b096e242be2f6e9f461ee27ecbf5468524203bab3f04bb1ff1";
    aarch64-linux = artifact "15871cfb8845622c003e07c03dc7ceca89e58ad9173d77221285872f1d566e4d";
    # Universal .pkg (Intel and Apple Silicon)
    aarch64-darwin = artifact "66323d60911101a2b92cdb413583f4560a65e38fac7f08148c60571811de5fff";
    x86_64-darwin = srcs.aarch64-darwin;
  };

  meta = {
    description = "Thincast Remote Desktop Client (RDP)";
    homepage = "https://thincast.com/en/products/client";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = builtins.attrNames srcs;
    mainProgram = "rdc";
  };

  # The .pkg holds the client, the RD WebAccess client and an updater; Nix
  # does the updating. Its install scripts only remove an older install.
  darwin = stdenv.mkDerivation {
    pname = "thincast-client";
    inherit version meta;
    src = srcs.${stdenv.hostPlatform.system};

    nativeBuildInputs = [
      cpio
      xar
    ];

    unpackPhase = ''
      runHook preUnpack
      xar -xf $src
      runHook postUnpack
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p $out/Applications
      gzip -dc tcc.pkg/Payload | (cd $out/Applications && cpio -id --quiet)
      rm -r "$out/Applications/Thincast Client Updater.app"
      runHook postInstall
    '';

    # Signed bundles: leave them as they are.
    dontFixup = true;
  };

  # The tarball is the Flatpak's /app: its own FreeRDP, Kerberos and PC/SC
  # libraries (found via $ORIGIN/../lib); Qt and the rest come from the
  # KDE runtime there, and from nixpkgs here.
  linux = stdenv.mkDerivation {
    pname = "thincast-client";
    inherit version meta;
    src = srcs.${stdenv.hostPlatform.system};

    dontUnpack = true;

    nativeBuildInputs = [
      autoPatchelfHook
      libsForQt5.wrapQtAppsHook
    ];

    buildInputs = [
      libsForQt5.qtbase
      libsForQt5.qtlocation # Qt5Positioning
      libsForQt5.qtsvg
      libsForQt5.qtx11extras
      cups # printer redirection, bundled lpr
      glib
      gnutls
      gst_all_1.gstreamer
      gst_all_1.gst-plugins-base # libgstapp
      icu77
      libgcrypt
      libopus
      libpulseaudio
      nspr
      nss
      openssl
      stdenv.cc.cc.lib
      systemdLibs # libudev
      libX11
      libxcb
      wayland
      zlib
    ];

    installPhase = ''
      runHook preInstall
      mkdir -p $out
      tar xf $src -C $out
      # Flatpak-only leftovers (/var stubs, a pcscd unit for the sandbox)
      rm -r $out/var $out/lib/systemd
      # Helpers it bundles for the sandbox: off PATH, so they don't shadow
      # the system's xprop, lpr, secret-tool, pcsc-spy; rdc still finds them.
      mkdir -p $out/libexec/thincast-client
      for tool in xprop lpr secret-tool pcsc-spy; do
        mv $out/bin/$tool $out/libexec/thincast-client/
      done
      runHook postInstall
    '';

    preFixup = ''
      qtWrapperArgs+=(--prefix PATH : $out/libexec/thincast-client)
    '';
  };
in
if stdenv.hostPlatform.isDarwin then darwin else linux
