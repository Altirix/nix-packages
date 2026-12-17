#!/usr/bin/env bash
# Run by .github/workflows/release.yml: every check in the flake, as a JSON matrix of { check, freeDisk }. freeDisk is
# true for the checks in .github/ci.json `freeDisk.checks`, whose closures outgrow the runner's free disk.
set -euo pipefail

nix eval --json .#checks.x86_64-linux --apply builtins.attrNames \
  | jq -c --slurpfile ci .github/ci.json 'map({ check: ., freeDisk: (. as $c | $ci[0].freeDisk.checks | index($c) != null) })'
