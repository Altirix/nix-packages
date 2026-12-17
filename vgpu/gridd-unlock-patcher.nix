# Patches nvidia-gridd to trust a licence server's root certificate. 18.x and later guests need it for FastAPI-DLS.
# From vgpu4nixos (https://github.com/mrzenc/vgpu4nixos, MIT, LICENSE.vgpu4nixos).
{
  stdenv,
  fetchFromGitLab,
  cmake,
  pkg-config,
  lief,
}:

stdenv.mkDerivation (finalAttrs: {
  pname = "gridd-unlock-patcher";
  version = "1.1";

  src = fetchFromGitLab {
    domain = "git.collinwebdesigns.de";
    owner = "vGPU";
    repo = finalAttrs.pname;
    rev = "16fb0727724d1dd9b1f57e4ac619cdab64e595fb";
    hash = "sha256-kho3DIepg52HF1ktcLadKg3jUsyvVWQr3q3wiAmWHkM=";
  };

  # The build fetches LIEF with CPM; use nixpkgs' LIEF source instead.
  patches = [ ./remove-cpm.patch ];

  preConfigure = "cd src";

  nativeBuildInputs = [
    cmake
    pkg-config
  ];

  cmakeFlags = [
    "-DCMAKE_BUILD_TYPE=Release"
    "-DLIEF_SRC_ADDED=TRUE"
    "-DLIEF_SRC_SOURCE_DIR=${lief.src}"
  ];

  installPhase = ''
    runHook preInstall
    install -Dm755 gridd-unlock-patcher $out/bin/gridd-unlock-patcher
    runHook postInstall
  '';

  meta.mainProgram = "gridd-unlock-patcher";
})
