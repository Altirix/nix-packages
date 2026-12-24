{ fetchPnpmDeps, pnpm_10, src, version, hash }:

# The pnpm store for the server and the web app: a fixed-output fetch of what pnpm-lock.yaml lists for @finance/api and
# @finance/web. The hash is in default.nix and moves with pnpm-lock.yaml.
fetchPnpmDeps {
  pname = "finance";
  inherit src version hash;
  pnpm = pnpm_10;
  pnpmWorkspaces = [ "@finance/api..." "@finance/web..." ];
  fetcherVersion = 5;
}
