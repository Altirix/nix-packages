# delegate-mcp's tests (checks/delegate-mcp.py), against its source with the libraries the package has. No network: the
# gateway is a function in the tests.
{ pkgs }:
pkgs.runCommand "delegate-mcp-tests" {
  nativeBuildInputs = [ (pkgs.python3.withPackages (p: [ p.mcp p.httpx p.regex p.pytest ])) ];
} ''
  DELEGATE_MCP=${../mcp/delegate-mcp.py} pytest -q -p no:cacheprovider ${./delegate-mcp.py}
  touch $out
''
