#!/usr/bin/env bash
# Run by .github/workflows/update-flake-lock.yml: updates every input on $BRANCH, opens or refreshes its pull
# request, and starts release.yml on it, so every check builds (a pull request opened by the workflow's token starts
# no workflows itself).
set -euo pipefail

git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

before="$(git rev-parse HEAD)"
nix flake update --commit-lock-file
if [ "$(git rev-parse HEAD)" = "$before" ]; then
  echo "every input is up to date"
  exit 0
fi

# The branch only ever holds this one commit on top of $BASE.
git push --force origin "HEAD:refs/heads/$BRANCH"

body="$(git log -1 --format=%b)"
if [ -z "$(gh pr list --head "$BRANCH" --base "$BASE" --state open --json number --jq '.[].number')" ]; then
  gh pr create --head "$BRANCH" --base "$BASE" --title "flake: update inputs" --body "$body"
else
  gh pr edit "$BRANCH" --body "$body"
fi

gh workflow run release.yml --ref "$BRANCH"
