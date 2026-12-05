{
  description = "Packages for the homelab (Altirix/nix-config): KiCad master, REA and Ghidra, MCP servers";

  # Pinned on its own rather than following nix-config's: what CI builds and pushes to the cache is only what a host
  # asks for while both come from this repo's nixpkgs. flake.lock is updated weekly (.github/workflows).
  inputs.nixpkgs.url = "github:nixos/nixpkgs/nixos-26.05";

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
    in
    {
      packages.${system} = import ./packages.nix pkgs;

      # Every package is a check, so CI builds each in its own job and caches it, with the lint check beside them.
      checks.${system} = self.packages.${system} // {
        lint = import ./checks/lint.nix { inherit self pkgs; };
      };
    };
}
