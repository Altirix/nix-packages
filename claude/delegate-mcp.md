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
| Secret files and directories refused by name | No parsing and no key needed. One rule (`secret_reason`) for listing, search and reading, over every part of the path. `secrets*.yaml` is refused even when sops encrypted. |
| Settings read at every call | A rotated key file works without a restart. `DELEGATE_CONCURRENCY` is read once. |
| Glob walk with `os.walk`, no directory links | `glob.glob` follows links and can loop. The walk stops at 500 matches or 50000 entries. |
| Globs outside the roots give a count | Names outside the roots must not reach the caller or the model. |
| File opened once, checked on the descriptor | Closes the gap between the check and the read. Read is capped at limit plus one byte. |
| `wait_for` around each gateway request | The httpx timeout is per read, so a gateway that drips bytes needs a hard deadline. |
| httpx and httpcore loggers at WARNING | The INFO line prints the URL, and a base URL may hold credentials. |
| `agent` tools are read-only, and each uses `vet` and `read_capped` | A weak model chooses the paths, so every path gets the checks of `ask`. |
| `list_dir` and `grep` hide refused files without naming them in grep hits | A search must not leak a secret's contents. A listing gives a count of hidden entries. |
| Tool errors go back to the model as results | Small models send bad JSON and wrong names. A readable error lets them retry. |
| Last turn uses `tool_choice: none` and keeps `tools` | Some backends refuse a history with tool calls when the request has no tools. |
| grep matches only the first 1000 characters of a line, with the `regex` module and a 20 s limit | `re` cannot be stopped, and a thread cannot be cancelled: a slow pattern such as `(a\|aa)+$` would spin until the server exits. |
| Cache only answers with `finish_reason` `stop` | A cut-off answer would come back for 7 days. A gateway that reports no reason gets no cache. |
| Literal names before patterns | Next.js and others name files `[id].tsx`. An existing file wins, and a part spelled the same matches. |
| Cache only answers from the first model | The key names the first model. A fallback's answer under it would show the wrong model on a hit. |
| `agents` turns any task failure into that task's result | One bad task must not lose the other results. |
| No forge-style repair of malformed calls | Put a repair proxy (for example forge) in front of weak local models, at the gateway. |
| Fallbacks in the server, not the gateway | Works with any OpenAI-compatible gateway. A `Route` stays on the model it reached. |
| Cache in the server | Bifrost's semantic cache needs a vector store. A content hash key is exact and needs nothing. |
| narsil as a long-lived child, started lazily | Indexing takes seconds to minutes, so one index serves every `agent` call. The child gets no `DELEGATE_` variable. |
| narsil results filtered by backticked paths | narsil indexes secret-named code files (seen: `credentials.py`). Its output puts paths in backticks. A `**File**` header on a refused file withholds the whole result. |
| Index tool arguments filtered to the schema | The model cannot set `repo` or other narsil arguments. |
| Patches as diffs, never written | The orchestrator reviews and applies them. No write access for weak models. |
| `asyncio.timeout` around the whole agent loop | `DELEGATE_TIMEOUT` is per request; 20 turns of it is too long. |

## How to test again

| Step | Command |
| --- | --- |
| Build | `nix build .#delegate-mcp` |
| Lint | `nix build .#checks.x86_64-linux.lint` |
| Tests | `nix build -L .#checks.x86_64-linux.delegate-mcp-tests` (`checks/delegate-mcp.py`, in the pull request CI) |
| Functional | For what the tests do not cover: run a fake OpenAI server (`/v1/models`, `/v1/chat/completions`) outside the repo. Start the built binary over stdio with the `mcp` client from the Python in its shebang. Set `DELEGATE_BASE_URL` to the fake. |

New files must be known to git (`git add -N`) before nix sees them.

## What was proven

| Claim | State |
| --- | --- |
| Build, flake8 of the writer, ruff, statix, deadnix | Proven |
| Path in root, `../` escape, symlink escape, `.env`, symlink to `.env`, `.git/`, binary, file and total limits | Proven against a fake gateway |
| `private=true` with and without `DELEGATE_PRIVATE_MODELS`, and with a non-private model | Proven |
| Gateway down, HTTP 500 with the key echoed in the body | Clean tool error, key replaced by `***` |
| Each secret name and dir in the lists, `.*` glob, key file by path and by name | Proven against the built binary |
| `/etc/*` gives a count only, link loop with `src/**/*.txt` is quick, growing file capped, dripping gateway times out | Proven |
| `DELEGATE_ROOTS=":"` | Clear error |
| `agent`: secrets hidden in `list_dir` and `grep`, `.env`, `.ssh/`, `../` and link escapes, binary, bad JSON, unknown tool, bad regex, wrong arguments, step limit, `private=true` | Proven against a fake gateway that sends scripted tool calls |
| Fallback on 429, cache hit and file change, citation check (IP:port and URLs ignored), agent timeout, `propose_edit` (not found, ambiguous, secret file), `agents` in parallel and with no task | Proven against a scripted fake gateway |
| narsil tools against the real narsil-mcp 1.9.0: `repo` argument dropped, `credentials.py` definition withheld, its reference lines dropped | Proven |
| `(a\|aa)+$` over a 1000-character line stops after 20 s, and the next call works; a fallback answer is not cached, a first-model answer is; a bad `DELEGATE_NARSIL_COMMAND` gives an error for each `agents` task | Proven against a scripted fake gateway |
| Real gateway (Bifrost) and real models with tool calling | Not tested |
