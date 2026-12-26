{ callPackage, fetchFromGitHub, localSrc ? null }:

# Finance, one person's investments over time (Altirix/finance): the API (finance-server) and the web app's static
# files (finance-web), both from one commit and one pnpm store. The NixOS module that runs them is module.nix (the
# flake's nixosModules.finance), see README.md.
#
# To bump: set version to the release and rev to its tag's commit, set the source hash to "" and build
# (nix build .#finance-server), then copy the hash from the mismatch error. The pnpm deps hash moves only when
# pnpm-lock.yaml does: then set it to "" too and build again. `localSrc` builds a local checkout or `git archive` export
# instead of the fetch.
let
  version = "0.1.0";
  src =
    if localSrc != null then
      localSrc
    else
      fetchFromGitHub {
        owner = "Altirix";
        repo = "Finance";
        rev = "aecf3d2dbda14a6b9eff2d64820c473d65778073"; # v0.1.0
        hash = "sha256-1CpK1YCYewUP2fiuIE/HZfAmbPi5GZUocB6lXu25FUs=";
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
