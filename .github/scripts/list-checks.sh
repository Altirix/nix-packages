#!/usr/bin/env bash
# Run by .github/workflows/release.yml: every check in the flake, as a JSON matrix of
# { check, system, runner, name, freeDisk }. An aarch64 check builds on an arm runner. freeDisk is true for the checks in
# .github/ci.json `freeDisk.checks`, whose closures outgrow the runner's free disk.
set -euo pipefail

nix eval --json .#checks --apply 'builtins.mapAttrs (_: builtins.attrNames)' \
  | jq -c --slurpfile ci .github/ci.json '
      { "x86_64-linux": "ubuntu-24.04", "aarch64-linux": "ubuntu-24.04-arm" } as $runners
      | [ to_entries[] | .key as $system | .value[] as $check | {
          check: $check,
          system: $system,
          runner: $runners[$system],
          name: (if $system == "x86_64-linux" then $check else "\($check) (\($system))" end),
          freeDisk: ($ci[0].freeDisk.checks | index($check) != null)
        } ]'
