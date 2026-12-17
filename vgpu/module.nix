# NVIDIA vGPU host (guest = false) and guest (guest = true) driver. Imported by flake.nix as nixosModules.vgpu-host and
# nixosModules.vgpu-guest. The driver is built on the system that uses it, from a release the system gives: this flake
# holds no driver and no release (README.md).
# From vgpu4nixos (https://github.com/mrzenc/vgpu4nixos, MIT, LICENSE.vgpu4nixos), its host.nix, guest.nix and utils.nix.
guest:
{ config, lib, pkgs, ... }:

let
  cfg = config.hardware.nvidia.vgpu;
  inherit (lib) mkOption mkDefault types;
  r = cfg.release;

  zipName = "NVIDIA-GRID-Linux-KVM-${r.host}-${r.guest}-${r.windows}.zip";
  downloadPage = "https://www.nvidia.com/object/vGPU-software-driver.html";

  # The host driver comes only in the GRID zip, which NVIDIA hands out to licence holders: it is added to the store
  # by hand. The guest driver is public.
  src =
    if guest then
      pkgs.fetchurl {
        url = "https://storage.googleapis.com/nvidia-drivers-us-public/GRID/vGPU${r.name}/NVIDIA-Linux-x86_64-${r.guest}-grid.run";
        hash = r.guestHash;
      }
    else
      pkgs.requireFile {
        name = zipName;
        hash = r.zipHash;
        url = downloadPage;
        message = ''
          ${zipName} is not public. Download it from ${downloadPage}, then add it to the store, as root:
            nix-store --add-fixed sha256 ${zipName}
        '';
      };

  griddUnlock = lib.optionalString (guest && cfg.griddUnlock.rootCaFile != null) ''
    ${lib.getExe (pkgs.callPackage ./gridd-unlock-patcher.nix { })} -g nvidia-gridd -c ${cfg.griddUnlock.rootCaFile}
  '';

  # Linux 6.12.120 backported half of 6.17's irqbypass rework: `producer.token` became `eventfd`, and
  # irq_bypass_register_producer takes (producer, eventfd). The driver knows only the old call and 6.17's
  # (producer, eventfd, irq). This adds the two-argument call for a kernel without `token` and without the 6.17 form,
  # and keeps the old call otherwise, so it is right on every kernel. A release with other lines here is left as it
  # is: if it still lacks the two-argument call, the kernel module does not compile, so the build shows it.
  hostKernelFixes = ''
    substituteInPlace kernel/nvidia-vgpu-vfio/nvidia-vgpu-vfio.c --replace-quiet \
      '#else
        ret = irq_bypass_register_producer(&vgpu_dev->intr_info.msix[vector].producer);' \
      '#elif !defined(NV_IRQ_BYPASS_PRODUCER_HAS_TOKEN)
        ret = irq_bypass_register_producer(&vgpu_dev->intr_info.msix[vector].producer, trigger);
    #else
        ret = irq_bypass_register_producer(&vgpu_dev->intr_info.msix[vector].producer);'
  '';

  driver = config.boot.kernelPackages.callPackage ./driver.nix {
    inherit src guest;
    version = if guest then r.guest else r.host;
    postPatch = if guest then griddUnlock else hostKernelFixes;
  };
in
{
  options.hardware.nvidia.vgpu = {
    enable = lib.mkEnableOption "the NVIDIA vGPU ${if guest then "guest (GRID)" else "host"} driver";

    release = mkOption {
      description = ''
        The vGPU release to build. The host and its guests must run the same one. Versions and file names are on
        NVIDIA's release notes for the release.
      '';
      example = lib.literalExpression ''
        {
          name = "19.6";
          host = "580.178.05";
          guest = "580.178.04";
          windows = "582.78";
          zipHash = "sha256-...";
          guestHash = "sha256-...";
        }
      '';
      type = types.submodule {
        options = {
          name = mkOption {
            type = types.str;
            description = "The release, as NVIDIA numbers it (19.6). Part of the guest driver's URL.";
          };
          host = mkOption {
            type = types.str;
            description = "The host (vgpu-kvm) driver version.";
          };
          guest = mkOption {
            type = types.str;
            description = "The Linux guest (grid) driver version.";
          };
          windows = mkOption {
            type = types.str;
            description = "The Windows guest driver version. Only part of the zip's name.";
          };
          zipHash = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = "SRI hash of the GRID zip: `nix hash file --type sha256 <zip>`. A host needs it.";
          };
          guestHash = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = ''
              SRI hash of the guest .run file: `nix store prefetch-file <url>`, the URL is in module.nix. A guest
              needs it.
            '';
          };
        };
      };
    };
  }
  // lib.optionalAttrs guest {
    griddUnlock.rootCaFile = mkOption {
      type = types.nullOr types.path;
      default = null;
      description = ''
        Root certificate of the licence server (FastAPI-DLS). 18.x and later guests only trust a licence server
        whose certificate is built into nvidia-gridd: this patches it in. null: gridd is not patched.
      '';
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = pkgs.stdenv.hostPlatform.system == "x86_64-linux";
            message = "hardware.nvidia.vgpu: the vGPU driver is only for x86_64-linux.";
          }
          {
            assertion = (if guest then r.guestHash else r.zipHash) != null;
            message = "hardware.nvidia.vgpu.release.${if guest then "guestHash" else "zipHash"} is not set.";
          }
        ];

        # vGPU releases target the RHEL 10 kernel, so stay on the LTS that matches it.
        boot.kernelPackages = mkDefault pkgs.linuxPackages_6_12;

        hardware.nvidia = {
          package = driver;
          # The vGPU driver has no open kernel modules, and no GSP firmware is extracted.
          open = mkDefault false;
          gsp.enable = mkDefault false;
          # Built without nvidia-settings and nvidia-persistenced.
          nvidiaSettings = false;
          nvidiaPersistenced = false;
        };
      }

      (lib.mkIf (!guest) {
        # The card stays with the host. nixpkgs' nvidia module only loads the driver for an X server, so load it here.
        boot = {
          blacklistedKernelModules = [
            "nouveau"
            "nvidiafb"
          ];
          extraModulePackages = [ driver.bin ];
          kernelModules = [
            "nvidia"
            "nvidia-vgpu-vfio"
          ];
        };
        environment.systemPackages = [ driver.bin ];
        environment.etc."nvidia/vgpu/vgpuConfig.xml".source = driver + /vgpuConfig.xml;

        # The zip was added by hand: keep it, or garbage collection deletes it and the next build stops for it.
        system.extraDependencies = [ src ];

        systemd.services.nvidia-vgpud = {
          description = "NVIDIA vGPU Daemon";
          wants = [ "syslog.target" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "forking";
            ExecStart = "${lib.getBin driver}/bin/nvidia-vgpud";
            ExecStopPost = "${pkgs.coreutils}/bin/rm -rf /var/run/nvidia-vgpud";
          };
          restartIfChanged = false;
        };
        systemd.services.nvidia-vgpu-mgr = {
          description = "NVIDIA vGPU Manager Daemon";
          wants = [ "syslog.target" ];
          wantedBy = [ "multi-user.target" ];
          requires = [ "nvidia-vgpud.service" ];
          after = [ "nvidia-vgpud.service" ];
          serviceConfig = {
            Type = "forking";
            KillMode = "process";
            ExecStart = "${lib.getBin driver}/bin/nvidia-vgpu-mgr";
            ExecStopPost = "${pkgs.coreutils}/bin/rm -rf /var/run/nvidia-vgpu-mgr";
          };
          restartIfChanged = false;
        };
      })

      (lib.mkIf guest {
        assertions = [
          {
            assertion = cfg.griddUnlock.rootCaFile != null -> lib.versionAtLeast r.guest "570.124.03";
            message = "hardware.nvidia.vgpu.griddUnlock: only 18.x and later releases.";
          }
        ];

        # Selects the driver for nixpkgs' nvidia module. No X server is enabled.
        services.xserver.videoDrivers = [ "nvidia" ];
        hardware.nvidia.modesetting.enable = mkDefault true;

        systemd.services.nvidia-gridd = {
          description = "NVIDIA Grid Daemon";
          wants = [ "network-online.target" ];
          after = [
            "systemd-resolved.service"
            "network-online.target"
          ];
          wantedBy = [ "multi-user.target" ];
          environment.LD_LIBRARY_PATH = "${lib.getOutput "out" driver}/lib";
          serviceConfig = {
            Type = "forking";
            ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p /var/lib/nvidia";
            ExecStart = "${lib.getBin driver}/bin/nvidia-gridd";
            ExecStopPost = "${pkgs.coreutils}/bin/rm -rf /var/run/nvidia-gridd";
          };
          restartIfChanged = false;
        };
        systemd.services.nvidia-topologyd = {
          description = "NVIDIA Topology Daemon";
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "forking";
            ExecStart = "${lib.getBin driver}/bin/nvidia-topologyd";
          };
          restartIfChanged = false;
        };

        environment.etc = {
          "nvidia/gridd.conf.template".source = driver + /gridd.conf.template;
          "nvidia/nvidia-topologyd.conf.template".source = driver + /nvidia-topologyd.conf.template;
        };
      })
    ]
  );
}
