{ fetchPnpmDeps, pnpm_10, src, version, hash }:

# The pnpm store for the balance server and web app: a fixed-output fetch of every package that pnpm-lock.yaml lists
# for @balance/api, @balance/worker and @balance/web and their workspace dependencies. Those of the web app include
# tools/ci, so Playwright's package is in it, its browsers are not. Nothing of tests/ is fetched. The hash is in default.nix and
# moves with pnpm-lock.yaml.
fetchPnpmDeps {
  pname = "balance";
  inherit src version hash;
  pnpm = pnpm_10;
  pnpmWorkspaces = [ "@balance/api..." "@balance/worker..." "@balance/web..." ];
  fetcherVersion = 5;
}
