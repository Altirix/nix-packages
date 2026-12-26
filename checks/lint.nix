# Lint for the whole repo (checks/lint.sh), run as a flake check.
{ self, pkgs }:
pkgs.runCommand "lint" {
  src = self;
  nativeBuildInputs = with pkgs; [ deadnix statix nixf-diagnose shellcheck ruff actionlint lychee cacert findutils ];
} (builtins.readFile ./lint.sh)
