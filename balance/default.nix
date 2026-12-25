{
  callPackage,
  fetchFromGitHub,
  localSrc ? null,
  # The VM test builds the release before this one too (vm.nix).
  release ? {
    version = "0.8.0";
    rev = "4868bce74f20576da42fc3c284b85aeff99cd46f"; # v0.8.0
    hash = "sha256-ApBRYqvYDgpc7wj9gSkIqREO+qbMVXwU8eIcQP4kiCU=";
    pnpmDepsHash = "sha256-z+up2M9nPfeLJVnj95sq544kmjaCL0+6Ida3dIlAack=";
  },
}:

# Balance, a self-hosted bill splitting server: the API, worker, migration job and balance-admin (balance-server),
# and the web app's static files (balance-web), both from one commit of Altirix/balance and one pnpm store. The NixOS
# module that runs them is module.nix (the flake's nixosModules.balance), its checks are checks.nix; see README.md.
#
# To bump: move the values of `release` to `previous` in vm.nix, set the new rev and version, set the source hash to "" and build (nix build .#balance-server),
# then copy the hash from the mismatch error. The pnpm deps hash moves only when pnpm-lock.yaml does (git diff
# <old>..<new> -- pnpm-lock.yaml in a clone): if it moved, set it to "" too and build again for the new one. Then
# build the smoke checks (nix build .#checks.x86_64-linux.balance-smoke-open). `localSrc` builds a local checkout or
# `git archive` export instead of the fetch.
let
  inherit (release) version;
  src =
    if localSrc != null then
      localSrc
    else
      fetchFromGitHub {
        owner = "Altirix";
        repo = "balance";
        inherit (release) rev hash;
      };
  pnpmDeps = callPackage ./pnpm-deps.nix {
    inherit src version;
    hash = release.pnpmDepsHash;
  };
in
{
  balance-server = callPackage ./server.nix { inherit src version pnpmDeps; };
  balance-web = callPackage ./web.nix { inherit src version pnpmDeps; };
}
