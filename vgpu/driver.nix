/*
  Copyright (c) 2003-2024 Eelco Dolstra and the Nixpkgs/NixOS contributors

  Original source code:
  https://github.com/NixOS/nixpkgs/blob/85149743aab230dfbf3ffd538a8dd44972883b59/pkgs/os-specific/linux/nvidia-x11/generic.nix

  From vgpu4nixos (https://github.com/mrzenc/vgpu4nixos, MIT, LICENSE.vgpu4nixos). Changed here: one function,
  called by module.nix with the system's kernel and the driver file; no vGPU-Unlock-patcher, no merged driver, no
  nvidia-settings or nvidia-persistenced (headless); the kernel modules are signed with kmodigest (builder.sh).
*/
{
  lib,
  stdenv,
  buildPackages,
  pkgs,
  pkgsi686Linux,
  kernel,
  kernelModuleMakeFlags ? [ ],
  bbe,
  perl,
  coreutils,
  gawk,
  pciutils,
  nukeReferences,
  makeWrapper,
  which,
  libarchive,
  unzip,
  jq,

  # The driver version: the host's (vgpu-kvm) or the guest's (grid).
  version,
  # The GRID zip (host), or the guest's .run file.
  src,
  guest ? false,
  postPatch ? "",
}:

let
  # A guest gets the graphics libraries and the 32-bit ones, a host only the vGPU manager.
  i686bundled = guest;

  libPathFor =
    pkgs:
    lib.makeLibraryPath (
      with pkgs;
      [
        libdrm
        libxext
        libx11
        libxv
        libxrandr
        libxcb
        zlib
        stdenv.cc.cc
        wayland
        libgbm
        libGL
        openssl
        dbus # for nvidia-powerd
      ]
    );

  self = stdenv.mkDerivation {
    name = "nvidia-vgpu-${version}-${kernel.version}";

    builder = ./builder.sh;

    inherit src version postPatch;
    inherit (stdenv.hostPlatform) system;
    useGLVND = true;
    useProfiles = true;
    guiBundled = guest;
    inherit i686bundled guest;
    kmodigest = lib.getExe buildPackages.kmodigest;

    postFixup = lib.optionalString (!guest) ''
      wrapProgram $bin/bin/sriov-manage \
        --set PATH ${
          lib.makeBinPath [
            coreutils
            pciutils
            gawk
          ]
        }
    '';

    outputs = [
      "out"
      "bin"
    ]
    ++ lib.optional i686bundled "lib32";
    outputDev = "bin";

    kernel = kernel.dev;
    kernelVersion = kernel.modDirVersion;

    makeFlags = kernelModuleMakeFlags ++ [
      "IGNORE_PREEMPT_RT_PRESENCE=1"
      "NV_BUILD_SUPPORTS_HMM=1"
      "SYSSRC=${kernel.dev}/lib/modules/${kernel.modDirVersion}/source"
      "SYSOUT=${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    ];

    hardeningDisable = [
      "pic"
      "format"
    ];

    dontStrip = true;
    dontPatchELF = true;

    libPath = libPathFor pkgs;
    libPath32 = lib.optionalString i686bundled (libPathFor pkgsi686Linux);

    buildInputs = lib.optional (!guest) pciutils;
    nativeBuildInputs = [
      perl
      nukeReferences
      makeWrapper
      which
      libarchive
      unzip
      jq
    ]
    ++ kernel.moduleBuildDependencies
    ++ lib.optional (!guest) bbe;

    disallowedReferences = [ kernel.dev ];

    # What nixpkgs' hardware.nvidia module reads from the package. `mod` is where it looks for the kernel modules,
    # which this driver keeps in `bin`. No open modules, settings, persistenced or fabric manager: module.nix turns
    # those off.
    passthru = {
      mod = self.bin;
      open = null;
      settings = { };
      persistenced = { };
      fabricmanager = throw "vgpu: NVIDIA datacenter drivers do not work with the vGPU driver (hardware.nvidia.datacenter).";
      compressFirmware = false;
      ibtSupport = true;
    };

    meta = {
      description = "NVIDIA vGPU ${if guest then "guest (GRID)" else "host"} driver";
      license = lib.licenses.unfree;
      platforms = [ "x86_64-linux" ];
      # Resolves the collision with xorg-server's lib/xorg/modules/extensions/libglx.so.
      priority = 4;
    };
  };
in
self
