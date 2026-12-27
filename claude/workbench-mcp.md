# workbench-mcp

Notes for AI sessions. `mcp/workbench-mcp.py` is the source, `checks/workbench-mcp.py` its tests.

| Test (2026-12-27) | Result |
|---|---|
| `nix build .#checks.x86_64-linux.workbench-mcp-tests`: every tool over stdio with a real MCP client | Passed |

## Things to know

- It confines nothing. The caller's shell can do what its user can, so whoever runs it gives it a sandbox.
- `shell_run` and `job_status` wait 200 seconds at most: a claude.ai chat drops a call after 240.
- `bash` comes from the `PATH` it is started with, and so do the caller's tools. `rg` comes with the package.
- Jobs end with the server. Nothing tells a proxy in front of it that a job runs, so an idle limit there also counts for
  jobs.
