{
  description = "Packages for the homelab (Altirix/nix-config): KiCad master, REA and Ghidra, MCP servers, Balance, Switchboard, ContextHole, the pixel theme, the vGPU driver build";

  # Pinned on its own rather than following nix-config's: what CI builds and pushes to the cache is only what a host
  # asks for while both come from this repo's nixpkgs. flake.lock is updated weekly (.github/workflows).
  inputs.nixpkgs.url = "github:nixos/nixpkgs/nixos-26.11";

  # Switchboard's package and module live in its own repo, pinned to a release tag (switchboard/README.md).
  inputs.switchboard = {
    url = "github:Altirix/switchboard/v0.9.0";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  # ContextHole's package and module live in its own repo too, pinned to the commit of v0.2.0 (contexthole/README.md).
  inputs.contexthole = {
    url = "github:Altirix/ContextHole/d097da5d58d138bd28c5bc8db21f042818ee347f";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = { self, nixpkgs, switchboard, contexthole }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
    in
    {
      packages.${system} = import ./packages.nix pkgs // {
        switchboard = pkgs.callPackage ./switchboard { src = switchboard; };
        contexthole = pkgs.callPackage ./contexthole { src = contexthole; };
        # Its font is Switchboard's.
        pixel-theme = pkgs.callPackage ./pixel-theme { inherit switchboard; };
      };

      # The trap may run on an ARM server (contexthole/README.md). The only package here for another system than x86_64.
      packages.aarch64-linux.contexthole =
        nixpkgs.legacyPackages.aarch64-linux.callPackage ./contexthole { src = contexthole; };

      # services.balance, defaulting to this flake's balance-server and balance-web (balance/README.md).
      nixosModules.balance = import ./balance/module.nix { inherit self; };

      # services.finance, likewise (finance/README.md).
      nixosModules.finance = import ./finance/module.nix { inherit self; };

      # services.switchboard: upstream's module, defaulting to this flake's switchboard (switchboard/README.md).
      nixosModules.switchboard = { lib, pkgs, ... }: {
        imports = [ "${switchboard}/nix/module.nix" ];
        services.switchboard.package = lib.mkDefault self.packages.${pkgs.stdenv.hostPlatform.system}.switchboard;
      };

      # services.contexthole: upstream's module, defaulting to this flake's contexthole (contexthole/README.md).
      nixosModules.contexthole = { lib, pkgs, ... }: {
        imports = [ "${contexthole}/nix/module.nix" ];
        services.contexthole.package = lib.mkDefault self.packages.${pkgs.stdenv.hostPlatform.system}.contexthole;
      };

      # The NVIDIA vGPU driver's build, for a host and for a guest. Only the build: no driver is a package here, the
      # system gives the release and the host's zip (vgpu/README.md).
      nixosModules.vgpu-host = import ./vgpu/module.nix false;
      nixosModules.vgpu-guest = import ./vgpu/module.nix true;

      # Every package is a check, so CI builds each in its own job and caches it, with the lint check, delegate-mcp's tests, and Balance's
      # and Finance's own checks beside them.
      checks.${system} = self.packages.${system}
        // import ./balance/checks.nix { inherit self pkgs nixpkgs; }
        // import ./finance/checks.nix { inherit self pkgs nixpkgs; }
        // import ./vgpu/checks.nix { inherit self pkgs nixpkgs; }
        // {
        lint = import ./checks/lint.nix { inherit self pkgs; };
        delegate-mcp-tests = import ./checks/delegate-mcp.nix { inherit pkgs; };
        workbench-mcp-tests = import ./checks/workbench-mcp.nix { inherit self pkgs; };
        upstream-tests = import ./checks/upstream.nix { inherit pkgs; };
      };
      checks.aarch64-linux = self.packages.aarch64-linux;

      # The NixOS VM tests of Balance and Finance: not checks, CI's runners would take them slowly without KVM. Here rather
      # than under an output of their own, which `nix flake check` would warn about. nix build -L .#balance-vm-test
      legacyPackages.${system} = {
        balance-vm-test = import ./balance/vm.nix { inherit self pkgs; };
        finance-vm-test = import ./finance/vm.nix { inherit self pkgs; };
      };
    };
}
