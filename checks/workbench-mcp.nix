# workbench-mcp's tests (checks/workbench-mcp.py): the built program, called over stdio by a real MCP client.
{ self, pkgs }:
pkgs.runCommand "workbench-mcp-tests" {
  nativeBuildInputs = [ self.packages.x86_64-linux.workbench-mcp (pkgs.python3.withPackages (p: [ p.mcp p.pytest ])) ];
} ''
  export HOME="$TMPDIR"
  pytest -q -p no:cacheprovider ${./workbench-mcp.py}
  touch $out
''
