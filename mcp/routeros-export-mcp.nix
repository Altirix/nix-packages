{ writers, python3Packages }:

# A RouterOS `/export` file over MCP, read-only (routeros-export-mcp.py): menus, one menu's commands, a search. It
# reads one file and nothing else, so it needs no credential of the router and no way to reach it. Whoever runs it
# decides how the file gets there.
writers.writePython3Bin "routeros-export-mcp"
{
  libraries = [ python3Packages.mcp ];
  flakeIgnore = [ "E501" ];
}
  (builtins.readFile ./routeros-export-mcp.py)
