#!/usr/bin/env bash
# Run by .github/workflows/release.yml after a check: pushes what its build made to the attic cache (nix-config's
# modules/services/cache). Without $ATTIC_TOKEN (forks, Dependabot) it pushes nothing.
#
# Only the paths this job built: no signature (a path with one came from a cache, cache.nixos.org or the lab's) and
# not a download. A download is the output of a fixed-output derivation (a source, a pnpm store): anyone can fetch it
# again, and many jobs share the big ones, so each job pushing them filled the cache host's link.
set -euo pipefail

if [ -z "${ATTIC_TOKEN:-}" ]; then
  echo "no ATTIC_TOKEN, nothing pushed"
  exit 0
fi

nix build --inputs-from . nixpkgs#attic-client --out-link "$RUNNER_TEMP/attic"
attic="$RUNNER_TEMP/attic/bin/attic"
"$attic" login lab "$ATTIC_SERVER" "$ATTIC_TOKEN"

drv="$(nix path-info --derivation ".#checks.x86_64-linux.$CHECK")"
nix-store --query --requisites --include-outputs "$drv" | grep -v '\.drv$' \
  | xargs --no-run-if-empty nix path-info --json \
  | jq -r '(if type == "array" then .[] else to_entries[] | .value + {path: .key} end)
      | select((.signatures // []) == [])
      | select(((.ca // "") | startswith("fixed:")) and .deriver != null | not) | .path' > "$RUNNER_TEMP/made-paths"

echo "$(wc -l < "$RUNNER_TEMP/made-paths") paths made by this job"
[ -s "$RUNNER_TEMP/made-paths" ] || exit 0
"$attic" push --stdin --no-closure "lab:$ATTIC_CACHE" < "$RUNNER_TEMP/made-paths"
