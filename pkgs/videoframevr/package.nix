# VideoFrameVR: a VR video player for SteamVR on Linux (OpenXR), with an
# in-headset library, file browser and player menu; mpv decodes on the GPU
# (NVDEC). Not in nixpkgs, nor three of its dependencies: libsmb2, cgltf, and
# libudfread 1.2 (nixpkgs has 1.1.2), built here at the versions the project
# pins (packaging/release/sources.json).
{
  lib,
  stdenv,
  fetchFromGitHub,
  fetchurl,
  cmake,
  cargo,
  meson,
  ninja,
  pkg-config,
  glslang,
  rustc,
  rustPlatform,
  openxr-loader,
  mpv-unwrapped,
  glfw,
  pango,
  cairo,
  curl,
  gdk-pixbuf,
  glib,
  ffmpeg,
  sqlite,
  librsvg,
  libssh,
  libbluray,
  nlohmann_json,
  libGL,
  vulkan-loader,
  vulkan-headers,
}:
let
  libsmb2 = stdenv.mkDerivation {
    pname = "libsmb2";
    version = "6.3.0";
    src = fetchurl {
      url = "https://codeload.github.com/sahlberg/libsmb2/tar.gz/2bcb014b23a8c8cccf534eea8bda2fe5df453cfd";
      name = "libsmb2-2bcb014b.tar.gz";
      hash = "sha256-cnJ8K2uxk2e0Ik5lXNQeHYC0U7+RDpZ87FcEy7xAtYk=";
    };
    nativeBuildInputs = [ cmake ];
    cmakeFlags = [
      "-DCMAKE_POLICY_VERSION_MINIMUM=3.5"
      "-DBUILD_SHARED_LIBS=ON"
      "-DENABLE_LIBKRB5=OFF"
      "-DENABLE_GSSAPI=OFF"
      "-DENABLE_EXAMPLES=OFF"
    ];
    meta.license = lib.licenses.lgpl21Plus;
  };

  libudfread = stdenv.mkDerivation {
    pname = "libudfread";
    version = "1.2.0";
    src = fetchurl {
      url = "https://download.videolan.org/pub/videolan/libudfread/libudfread-1.2.0.tar.xz";
      hash = "sha256-u0d8vUz7/HeH2dBbce5ecEMPXP6/EpdJf36DVHlYBQ8=";
    };
    nativeBuildInputs = [
      meson
      ninja
    ];
    meta.license = lib.licenses.lgpl21Plus;
  };

  cgltf = fetchurl {
    url = "https://github.com/jkuhlmann/cgltf/archive/refs/tags/v1.15.tar.gz";
    name = "cgltf-1.15.tar.gz";
    hash = "sha256-hONSCS5c1qq39m3mLdtmvrXm8Y1BLKnRKVDXpVv+8lo=";
  };
in
stdenv.mkDerivation (finalAttrs: {
  pname = "videoframevr";
  version = "1.0.1";

  src = fetchFromGitHub {
    owner = "seaweeduk";
    repo = "VideoFrameVR";
    tag = "v${finalAttrs.version}";
    hash = "sha256-5ZGimDY4HijtNEN0ByAtGMDX6PHYXsiEsfJEXYZi3nA=";
  };

  patches = [
    # The desktop window shows the left, right or both eyes, a crop of what is
    # straight ahead for people watching (three zooms), the flat video itself,
    # or nothing: Video settings > Desktop window (saved), or --mirror= for one
    # run.
    ../../patches/videoframevr-desktop-window.patch
  ];

  cargoRoot = "pairing";

  cargoDeps = rustPlatform.fetchCargoVendor {
    inherit (finalAttrs)
      pname
      version
      src
      cargoRoot
      ;
    hash = "sha256-4kb3b2sNc/zEK3PF9FMYPzdFb8TuNg1MrCb8qEVmMUo=";
  };

  nativeBuildInputs = [
    cargo
    cmake
    pkg-config
    glslang # glslangValidator, for its shaders
    rustc
    rustPlatform.cargoSetupHook
  ];
  buildInputs = [
    openxr-loader
    mpv-unwrapped
    glfw
    pango
    cairo
    curl
    gdk-pixbuf
    glib
    ffmpeg
    sqlite
    librsvg
    libsmb2
    libssh
    libudfread
    libbluray
    nlohmann_json
    libGL
    vulkan-loader
    vulkan-headers
  ];

  # A release build: its version, checked against CHANGELOG.md.
  env.VIDEOFRAMEVR_RELEASE_VERSION = "v${finalAttrs.version}";

  preConfigure = ''
    mkdir -p cgltf
    tar -xzf ${cgltf} -C cgltf --strip-components=1
    cmakeFlagsArray+=(-DCGLTF_INCLUDE_DIR=$PWD/cgltf)
  '';

  meta = {
    description = "VR video player for SteamVR on Linux, with an in-headset library and player";
    homepage = "https://github.com/seaweeduk/VideoFrameVR";
    license = lib.licenses.gpl3Only;
    mainProgram = "videoframevr";
    platforms = [ "x86_64-linux" ];
  };
})
