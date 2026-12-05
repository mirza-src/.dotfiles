# Sound for xrdp sessions on PipeWire (xrdp only ships a PulseAudio module).
# The autostart entry runs load_pw_modules.sh in every desktop session; it
# does nothing unless the session is xrdp's ($XRDP_SESSION).
{
  lib,
  stdenv,
  fetchFromGitHub,
  autoreconfHook,
  pkg-config,
  makeWrapper,
  pipewire,
  pulseaudio,
  coreutils,
  gnused,
  gnugrep,
}:

stdenv.mkDerivation (finalAttrs: {
  pname = "pipewire-module-xrdp";
  version = "0.2";

  src = fetchFromGitHub {
    owner = "neutrinolabs";
    repo = "pipewire-module-xrdp";
    tag = "v${finalAttrs.version}";
    hash = "sha256-7UspJxpxFy/W15Hz4mtLCIxx42t+vpnRxNJk67BmWJk=";
  };

  nativeBuildInputs = [
    autoreconfHook
    pkg-config
    makeWrapper
  ];
  buildInputs = [ pipewire ];

  configureFlags = [
    "--with-module-dir=${placeholder "out"}/lib/pipewire-0.3"
    "--with-xdgautostart-dir=${placeholder "out"}/etc/xdg/autostart"
  ];

  # pw-cli loads the module into its own process: let it find this one next
  # to PipeWire's.
  postInstall = ''
    wrapProgram $out/libexec/pipewire-module-xrdp/load_pw_modules.sh \
      --prefix PATH : ${
        lib.makeBinPath [
          pipewire
          pulseaudio # pactl
          coreutils
          gnused
          gnugrep
        ]
      } \
      --set PIPEWIRE_MODULE_DIR $out/lib/pipewire-0.3:${pipewire}/lib/pipewire-0.3
  '';

  meta = {
    description = "PipeWire module for xrdp sound";
    homepage = "https://github.com/neutrinolabs/pipewire-module-xrdp";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
})
