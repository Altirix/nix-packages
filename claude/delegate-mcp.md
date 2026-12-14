# delegate-mcp: handoff

Read the delegate-mcp section of `README.md` first. This file has what a new session needs and a human does not.

## Rules from the owner

| Rule | Detail |
| --- | --- |
| Generic packaging | No values of the lab in `mcp/delegate-mcp.*`. Examples use `example.com`. The lab's settings belong in nix-config. |
| Short tool descriptions | They sit in the orchestrator's context all the time. One or two sentences each. |

## Design choices

| Choice | Reason |
| --- | --- |
| `httpx` for HTTP | It is in the `mcp` closure already. |
| `DelegateError` is a `ToolError` | The client gets a clean message. The server logs no traceback. |
| Secret files refused by name | No parsing and no key needed. `secrets*.yaml` is refused even when sops encrypted. |
| Settings read at every call | A rotated key file works without a restart. |

## How to test again

| Step | Command |
| --- | --- |
| Build | `nix build .#delegate-mcp` |
| Lint | `nix build .#checks.x86_64-linux.lint` |
| Functional | Run a fake OpenAI server (`/v1/models`, `/v1/chat/completions`) outside the repo. Start the built binary over stdio with the `mcp` client from the Python in its shebang. Set `DELEGATE_BASE_URL` to the fake. |

New files must be known to git (`git add -N`) before nix sees them.

## What was proven

| Claim | State |
| --- | --- |
| Build, flake8 of the writer, ruff, statix, deadnix | Proven |
| Path in root, `../` escape, symlink escape, `.env`, symlink to `.env`, `.git/`, binary, file and total limits | Proven against a fake gateway |
| `private=true` with and without `DELEGATE_PRIVATE_MODELS`, and with a non-private model | Proven |
| Gateway down, HTTP 500 with the key echoed in the body | Clean tool error, key replaced by `***` |
| Real LiteLLM gateway | Not tested |
