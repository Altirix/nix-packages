{ writers, python3Packages, ripgrep }:

# Files, a shell and background jobs over MCP, for a coding agent whose checkout is on this machine and not on its own
# (workbench-mcp.py). It confines nothing: run each session in a sandbox that holds one checkout and no key, such as a
# Switchboard session.
writers.writePython3Bin "workbench-mcp"
{
  libraries = [ python3Packages.mcp ];
  flakeIgnore = [ "E501" ];
  makeWrapperArgs = [ "--set-default" "WORKBENCH_RG" "${ripgrep}/bin/rg" ];
}
  (builtins.readFile ./workbench-mcp.py)
