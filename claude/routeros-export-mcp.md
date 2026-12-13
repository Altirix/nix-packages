# routeros-export-mcp

Notes for AI sessions. `mcp/routeros-export-mcp.py` is the source.

## What was tested (2026-12-13)

| Test | Result |
|---|---|
| `nix build .#routeros-export-mcp` (flake8 from `writePython3Bin`) | Passed |
| `nix build .#checks.x86_64-linux.lint` | Passed |
| All four tools over stdio, with a real 482-line export | Passed |
| `--hide` leaves a menu out of `export_info`, `export_menu`, `export_search` | Passed |
| A missing file, an unknown menu and a bad regular expression give a readable error | Passed |
| A change to the file shows in the next call, without a restart | Passed |

## How to test again

1. Build the package.
2. Start it with an export file as the argument. It speaks MCP on stdio, one JSON message in a line.
3. Send `initialize`, `notifications/initialized`, `tools/list`, then `tools/call`.

## Things to know

- nixpkgs has mcp 2.x. `FastMCP` is `MCPServer` there. Raise `ToolError` for a message the caller must see. Any
  other exception reaches the caller as `Error executing tool <name>` only.
- The parser joins wrapped lines: a line that ends in a backslash continues on the next line after four spaces.
- nix-config's VM test (`tests/mcp.nix`) is the test of the server behind mcp-proxy.
