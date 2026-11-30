{
  stdenv,
  lib,
  fetchFromGitHub,
  pkg-config,
  meson,
  ninja,
  wayland,
  wayland-protocols,
  wayland-scanner,
  libxkbcommon,
  libvncserver,
  libpthread-stubs,
  lzo,
  pixman,
  libuv,
  libglvnd,
  libjpeg,
  libpng,
  neatvnc,
  libx11,
  libdrm,
  aml,
  libgbm,
  ffmpeg,
  openssl,
}:

let
  metadata = import ./metadata.nix;
in
stdenv.mkDerivation rec {
  pname = "wlvncc";
  version = import ../version.nix metadata;

  src = fetchFromGitHub {
    owner = "any1";
    repo = "wlvncc";
    inherit (metadata) rev;
    inherit (metadata) sha256;
  };

  nativeBuildInputs = [
    pkg-config
    wayland-scanner
    meson
    ninja
  ];
  buildInputs = [
    wayland
    wayland-protocols
    libxkbcommon
    libvncserver
    libpthread-stubs
    lzo
    pixman
    libuv
    libglvnd
    libjpeg
    libpng
    neatvnc
    libx11
    libdrm
    aml
    libgbm
    ffmpeg
    openssl
  ];

  enableParallelBuilding = true;

  meta = with lib; {
    description = "A Wayland Native VNC Client";
    homepage = "https://github.com/any1/wlvncc";
    license = licenses.isc;
    platforms = platforms.linux;
    maintainers = with maintainers; [ colemickens ];
  };
}
