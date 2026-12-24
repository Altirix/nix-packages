{
  description = "Packages for the homelab (Altirix/nix-config): KiCad master, REA and Ghidra, MCP servers, Balance, Switchboard, ContextHole, the vGPU driver build";

  # Pinned on its own rather than following nix-config's: what CI builds and pushes to the cache is only what a host
  # asks for while both come from this repo's nixpkgs. flake.lock is updated weekly (.github/workflows).
  inputs.nixpkgs.url = "github:nixos/nixpkgs/nixos-26.11";

  # Switchboard's package and module live in its own repo, pinned to a release tag (switchboard/README.md).
  inputs.switchboard = {
    url = "github:Altirix/switchboard/v0.8.0";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  # ContextHole's package and module live in its own repo too, pinned to the commit of v0.1.0 (contexthole/README.md).
  inputs.contexthole = {
    url = "github:Altirix/ContextHole/c4e8be7102e56c195cc80e121231b311e785016f";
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
      };

      # services.balance, defaulting to this flake's balance-server and balance-web (balance/README.md).
      nixosModules.balance = import ./balance/module.nix { inherit self; };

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

      # Every package is a check, so CI builds each in its own job and caches it, with the lint check and Balance's
      # smoke and module checks beside them.
      checks.${system} = self.packages.${system}
        // import ./balance/checks.nix { inherit self pkgs nixpkgs; }
        // import ./vgpu/checks.nix { inherit self pkgs nixpkgs; }
        // {
        lint = import ./checks/lint.nix { inherit self pkgs; };
      };

      # Balance's NixOS VM test: not a check, CI's runners would take it slowly without KVM. Here rather than under an
      # output of its own, which `nix flake check` would warn about. nix build -L .#balance-vm-test
      legacyPackages.${system}.balance-vm-test = import ./balance/vm.nix { inherit self pkgs; };
    };
}
