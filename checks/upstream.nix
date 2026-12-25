# The upstream check's tests (checks/upstream.py), against .github/scripts/upstream.py. No network: upstream's answers are
# written in the tests, and the branches live in a git repo they make.
{ pkgs }:
pkgs.runCommand "upstream-tests" {
  nativeBuildInputs = [ pkgs.git (pkgs.python3.withPackages (p: [ p.pytest ])) ];
} ''
  export HOME="$TMPDIR"
  UPSTREAM=${../.github/scripts/upstream.py} pytest -q -p no:cacheprovider ${./upstream.py}
  touch $out
''
