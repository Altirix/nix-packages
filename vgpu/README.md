# vGPU

The build of the NVIDIA vGPU driver, as two NixOS modules: `nixosModules.vgpu-host` for the machine with the card, and
`nixosModules.vgpu-guest` for a VM that gets a vGPU slice. This flake has only the build. It has no driver: no
package, no release table and no NVIDIA file. The system that uses a module gives the release. The host also adds
NVIDIA's zip to its own store. So the driver is built only on that system, and this repo's CI and cache never hold it.

The code comes from [vgpu4nixos](https://github.com/mrzenc/vgpu4nixos) (MIT, [LICENSE.vgpu4nixos](LICENSE.vgpu4nixos)),
cut down to what a headless host and guest need.

| File | Use |
| --- | --- |
| `module.nix` | The options, the driver's source, the services. `guest` selects the host or guest part. |
| `driver.nix` | The driver derivation, built against the system's kernel. |
| `builder.sh` | Unpacks the driver, builds its kernel modules, signs them, installs everything. |
| `gridd-unlock-patcher.nix` | Patches the guest's `nvidia-gridd` to trust a licence server's root certificate. |
| `checks.nix` | A host and two guests evaluated, and the assertions. The driver is not built. |

## Options

| Option | Default | Use |
| --- | --- | --- |
| `hardware.nvidia.vgpu.enable` | `false` | Build and load the driver. |
| `hardware.nvidia.vgpu.release` | none | `{ name, host, guest, windows, zipHash, guestHash }`. Host and guests run the same release. |
| `hardware.nvidia.vgpu.griddUnlock.rootCaFile` | `null` | Guest only. The licence server's root certificate. 18.x and later. |

A host needs `zipHash`, a guest needs `guestHash`. The module sets `hardware.nvidia.package` and the kernel
(`linuxPackages_6_12` by default, the LTS that matches the RHEL 10 kernel vGPU targets).

## Use

```nix
inputs.nix-packages.url = "github:Altirix/nix-packages";
```

A host:

```nix
{ inputs, ... }:
{
  imports = [ inputs.nix-packages.nixosModules.vgpu-host ];

  hardware.nvidia.vgpu = {
    enable = true;
    release = {
      name = "19.6";
      host = "580.178.05";
      guest = "580.178.04";
      windows = "582.78";
      zipHash = "sha256-...";
    };
  };
}
```

The zip is not public. Get it from NVIDIA, then add it to the store of the machine that builds, as root:

```sh
nix hash file --type sha256 NVIDIA-GRID-Linux-KVM-<host>-<guest>-<windows>.zip
nix-store --add-fixed sha256 NVIDIA-GRID-Linux-KVM-<host>-<guest>-<windows>.zip
```

The system keeps the zip from then on (`system.extraDependencies`), so garbage collection does not delete it.

A guest gets its driver from NVIDIA's public download. Get its hash with:

```sh
nix store prefetch-file https://storage.googleapis.com/nvidia-drivers-us-public/GRID/vGPU<release>/NVIDIA-Linux-x86_64-<guest>-grid.run
```

The guest module runs `nvidia-gridd`. Its licence settings (`/etc/nvidia/gridd.conf`, the client token) are the
system's own. Both modules need unfree packages allowed for the driver.

## What the build changes

- The host driver gets a fix for Linux 6.12.120 and later, where `irq_bypass_register_producer` takes the eventfd.
  The fix is right on older kernels too.
- The kernel modules are signed with kmodigest. nixpkgs' module tree needs a `.ko.cer` file next to each module.
- No vGPU-Unlock-patcher, merged driver, nvidia-settings or nvidia-persistenced.
