{ fetchPnpmDeps, pnpm_10_latest, src, version, hash }:

# The pnpm store for the balance server and web app: a fixed-output fetch of every package that pnpm-lock.yaml lists
# for @balance/api, @balance/worker and @balance/web and their workspace dependencies. Nothing of tools/ or tests/ is
# fetched (the eval suite's onnxruntime-node, Playwright and its browsers stay out). The hash is in default.nix and
# moves with pnpm-lock.yaml.
fetchPnpmDeps {
  pname = "balance";
  inherit src version hash;
  pnpm = pnpm_10_latest;
  pnpmWorkspaces = [ "@balance/api..." "@balance/worker..." "@balance/web..." ];
  fetcherVersion = 5;
}
