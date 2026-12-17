#!/usr/bin/env bash
# Run by .github/workflows/release.yml after a check: pushes what its build made to the attic cache (nix-config's
# modules/services/cache). Without $ATTIC_TOKEN (forks, Dependabot) it pushes nothing.
#
# Only the paths without a signature: this job built or added them. A path with a signature came from a cache
# (cache.nixos.org, or the lab's cache where an earlier run pushed it), so this job does not upload it again.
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
      | select((.signatures // []) == []) | .path' > "$RUNNER_TEMP/made-paths"

echo "$(wc -l < "$RUNNER_TEMP/made-paths") paths made by this job"
[ -s "$RUNNER_TEMP/made-paths" ] || exit 0
"$attic" push --stdin --no-closure "lab:$ATTIC_CACHE" < "$RUNNER_TEMP/made-paths"
