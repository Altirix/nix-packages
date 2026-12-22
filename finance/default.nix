{ callPackage, fetchFromGitHub, localSrc ? null }:

# Finance, one person's investments over time (Altirix/finance): the API (finance-server) and the web app's static
# files (finance-web), both from one commit and one pnpm store. The NixOS module that runs them is module.nix (the
# flake's nixosModules.finance), see README.md.
#
# To bump: set rev and the commit's date in version, set the source hash to "" and build (nix build .#finance-server),
# then copy the hash from the mismatch error. The pnpm deps hash moves only when pnpm-lock.yaml does: then set it to ""
# too and build again. `localSrc` builds a local checkout or `git archive` export instead of the fetch.
let
  version = "0-unstable-2026-12-22";
  src =
    if localSrc != null then
      localSrc
    else
      fetchFromGitHub {
        owner = "Altirix";
        repo = "Finance";
        rev = "80c4896694a3d7771e9f1127c0e299e9eb0b5ec1";
        hash = "sha256-qWeZPUhBsOEJqaXmFolbNmuHoKEhVfbiXBZi8a6fWB8=";
      };
  pnpmDeps = callPackage ./pnpm-deps.nix {
    inherit src version;
    hash = "sha256-zUYwFyfILjaj3wQNILhTXmLG7oXvbya87QEL/ncP1NY=";
  };
in
{
  finance-server = callPackage ./server.nix { inherit src version pnpmDeps; };
  finance-web = callPackage ./web.nix { inherit src version pnpmDeps; };
}
