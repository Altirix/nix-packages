{ callPackage, fetchFromGitHub, localSrc ? null }:

# Balance, a self-hosted bill splitting server: the API, worker, migration job and balance-admin (balance-server),
# and the web app's static files (balance-web), both from one commit of Altirix/balance and one pnpm store. The NixOS
# module that runs them is module.nix (the flake's nixosModules.balance), its checks are checks.nix; see README.md.
#
# To bump: set rev and the commit's date in version, set the source hash to "" and build (nix build .#balance-server),
# then copy the hash from the mismatch error. The pnpm deps hash moves only when pnpm-lock.yaml does (git diff
# <old>..<new> -- pnpm-lock.yaml in a clone): if it moved, set it to "" too and build again for the new one. Then
# build the smoke checks (nix build .#checks.x86_64-linux.balance-smoke-open). `localSrc` builds a local checkout or
# `git archive` export instead of the fetch.
let
  version = "0.4.1";
  src =
    if localSrc != null then
      localSrc
    else
      fetchFromGitHub {
        owner = "Altirix";
        repo = "balance";
        rev = "bcc3f0ae83158bc6495f9737a861fc8d6e335ef6"; # v0.4.1
        hash = "sha256-CHrE9vFllYTY4v/7lzk1M1zleZ4vMj7gizVQa5gfv5g=";
      };
  pnpmDeps = callPackage ./pnpm-deps.nix {
    inherit src version;
    hash = "sha256-9U9mop3NoXLS0DvpQyvdg7ZCGZHcmmHPSo88EyANioM=";
  };
in
{
  balance-server = callPackage ./server.nix { inherit src version pnpmDeps; };
  balance-web = callPackage ./web.nix { inherit src version pnpmDeps; };
}
