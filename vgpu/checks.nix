# The vGPU modules' checks (flake.nix `checks`): a host and two guests evaluated, not built, and the assertions. The
# driver itself is not built: the host's needs NVIDIA's zip, which this repo neither has nor may hold (README.md).
{ self, pkgs, nixpkgs }:
let
  inherit (pkgs) lib;

  # A made-up release: the checks only evaluate, so no file is fetched and the hashes are never compared.
  release = {
    name = "19.6";
    host = "580.178.05";
    guest = "580.178.04";
    windows = "582.78";
    zipHash = lib.fakeHash;
    guestHash = lib.fakeHash;
  };

  evalSystem = module: config: nixpkgs.lib.nixosSystem {
    inherit (pkgs.stdenv.hostPlatform) system;
    modules = [
      module
      {
        boot.loader.grub.enable = false;
        fileSystems."/" = { device = "/dev/null"; fsType = "ext4"; };
        system.stateVersion = "26.05";
        nixpkgs.config.allowUnfree = true;
      }
      config
    ];
  };
  host = config: evalSystem self.nixosModules.vgpu-host config;
  guest = config: evalSystem self.nixosModules.vgpu-guest config;

  # Every check below must hold, or evaluation stops with its message.
  expect = what: cond: lib.assertMsg cond "vgpu: ${what}";
  units = sys: sys.config.systemd.units;
  driverOf = sys: sys.config.hardware.nvidia.package;

  hostSys = host { hardware.nvidia.vgpu = { enable = true; inherit release; }; };
  guestSys = guest { hardware.nvidia.vgpu = { enable = true; inherit release; }; };
  licensedSys = guest {
    hardware.nvidia.vgpu = {
      enable = true;
      inherit release;
      griddUnlock.rootCaFile = pkgs.writeText "root.pem" "";
    };
  };

  failing = sys: map (a: a.message) (lib.filter (a: !a.assertion) sys.config.assertions);
  expectAssertion = name: sys: needle:
    expect "assertion ${name}: expected a message with '${needle}', got ${builtins.toJSON (failing sys)}"
      (lib.any (lib.hasInfix needle) (failing sys));
in
{
  vgpu-module-host =
    let
      d = driverOf hostSys;
      kernel = hostSys.config.boot.kernelPackages.kernel;
    in
    assert expect "the host loads the vGPU kernel modules" (
      lib.all (m: lib.elem m hostSys.config.boot.kernelModules) [ "nvidia" "nvidia-vgpu-vfio" ]
    );
    assert expect "the host's modules come from the driver" (lib.elem d.bin hostSys.config.boot.extraModulePackages);
    assert expect "the host runs the vGPU daemons" (
      units hostSys ? "nvidia-vgpud.service" && units hostSys ? "nvidia-vgpu-mgr.service"
    );
    assert expect "no guest daemon on a host" (!(units hostSys ? "nvidia-gridd.service"));
    assert expect "the zip added by hand is kept from garbage collection" (
      lib.elem d.src hostSys.config.system.extraDependencies
    );
    assert expect "the driver is built for the system's kernel" (lib.hasInfix kernel.version d.name);
    assert expect "the kernel modules are signed" (d.drvAttrs.kmodigest != "");
    assert expect "the irqbypass fix is applied on the host" (lib.hasInfix "irq_bypass_register_producer" d.drvAttrs.postPatch);
    pkgs.writeText "vgpu-module-host" (builtins.unsafeDiscardStringContext hostSys.config.system.build.toplevel.drvPath);

  vgpu-module-guest =
    let
      d = driverOf guestSys;
      dl = driverOf licensedSys;
    in
    assert expect "a guest selects the driver for nixpkgs' nvidia module" (
      lib.elem "nvidia" guestSys.config.services.xserver.videoDrivers
    );
    assert expect "nixpkgs' nvidia module loads the guest's modules from the driver" (
      lib.elem d.bin guestSys.config.boot.extraModulePackages
    );
    assert expect "a guest runs gridd and topologyd" (
      units guestSys ? "nvidia-gridd.service" && units guestSys ? "nvidia-topologyd.service"
    );
    assert expect "no host daemon on a guest" (!(units guestSys ? "nvidia-vgpud.service"));
    assert expect "the guest driver is the public download of the release" (
      lib.hasInfix "vGPU${release.name}" (lib.head d.src.urls)
    );
    assert expect "gridd is left alone without a root certificate" (!(lib.hasInfix "gridd-unlock-patcher" d.drvAttrs.postPatch));
    assert expect "gridd is patched with a root certificate" (lib.hasInfix "gridd-unlock-patcher" dl.drvAttrs.postPatch);
    pkgs.writeText "vgpu-module-guest" (builtins.unsafeDiscardStringContext guestSys.config.system.build.toplevel.drvPath);

  vgpu-assertions =
    assert expectAssertion "host without the zip's hash"
      (host { hardware.nvidia.vgpu = { enable = true; release = release // { zipHash = null; }; }; })
      "release.zipHash";
    assert expectAssertion "guest without the driver's hash"
      (guest { hardware.nvidia.vgpu = { enable = true; release = release // { guestHash = null; }; }; })
      "release.guestHash";
    assert expectAssertion "gridd patch on a release before 18.x"
      (guest {
        hardware.nvidia.vgpu = {
          enable = true;
          release = release // { guest = "550.144.03"; };
          griddUnlock.rootCaFile = pkgs.writeText "root.pem" "";
        };
      })
      "griddUnlock";
    pkgs.writeText "vgpu-assertions" "ok";
}
