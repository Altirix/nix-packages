# Run by checks/lint.nix in the repo's source.
cd "$src" || exit 1
export HOME="$TMPDIR"
deadnix --fail --no-lambda-pattern-names .
statix check .
find . -name '*.nix' -print0 | xargs -0 nixf-diagnose
find . -name '*.sh' -print0 | xargs -0 shellcheck
find . -name '*.py' -print0 | xargs -0 ruff check --no-cache
actionlint .github/workflows/*.yml
# Relative links only, the build has no network.
find . -name '*.md' -print0 | xargs -0 lychee --offline --no-progress
touch "$out"
