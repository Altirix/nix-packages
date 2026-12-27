# nix-packages

The packages [nix-config](https://github.com/Altirix/nix-config) runs that nixpkgs lacks or has too old: KiCad's
development branch and the MCP server built against it, REA with its Ghidra, the smaller MCP servers, Switchboard,
ContextHole, and Balance and Finance with their NixOS modules. They build
here, on their own CI, and land in the lab's attic cache, so nix-config's hosts and checks pull them instead of
compiling KiCad on every change.

## Layout

```
flake.nix       packages.x86_64-linux.*, packages.aarch64-linux.contexthole, nixosModules.{balance,contexthole,finance,switchboard,vgpu-host,vgpu-guest}, and checks: every package, Balance's, Finance's and vGPU's checks, delegate-mcp's, workbench-mcp's and the upstream check's tests, lint
packages.nix    every package and what it's built with
kicad/          kicad-master, kicad-mcp-pro (+ its Python set, kicad-python), kicad-routing-tools
rea/            rea, rea-static, ghidra (12.2 with ARCompact)
mcp/            delegate-mcp, digikey-mcp, fdfdb, jlcpcb-mcp, mcp-searxng, mcp-victorialogs, narsil-mcp, paperless-mcp, routeros-export-mcp, supergateway, workbench-mcp
web/            agentgateway
balance/        balance-server, balance-web, the NixOS module services.balance, its checks and VM test (README.md)
finance/        finance-server, finance-web, the NixOS module services.finance, its check and VM test (README.md)
switchboard/    switchboard and services.switchboard from upstream's repo, a flake input at a release tag (README.md)
contexthole/    contexthole and services.contexthole from upstream's repo, a flake input at a release's commit (README.md)
pixel-theme/    the look of the lab's web pages: random pixel backgrounds and crabs, drawn at build time (README.md)
vgpu/           the NVIDIA vGPU driver's build as NixOS modules, no driver (README.md)
checks/         the lint check (deadnix, statix, nixf-diagnose, shellcheck, ruff, actionlint, doc links), delegate-mcp's, workbench-mcp's and the upstream check's tests
CLAUDE.md       the rules for AI assistant sessions
claude/         their working notes, not for humans
upstream.toml   where each package's new releases come from (.github/workflows/upstream.yml)
.github/        CI (workflows/checks.yml, release.yml, ci.json), the weekly upstream check and flake.lock pull request,
                Dependabot
```

What has to move together lives in one directory: `kicad-master` and kicad-python share KiCad's API definitions, and
REA checks the Ghidra version it gets. Each `.nix` file says where its source comes from and how to bump it.

## Building

```sh
nix build .#kicad-master
nix flake check
```

## Balance's NixOS module

`balance/` has a NixOS module, `services.balance`. Its default packages are the builds of this flake. The module has
no values of the lab, so any NixOS flake can use it. Add the input. Do not set `follows` for its nixpkgs:

```nix
inputs.nix-packages.url = "github:Altirix/nix-packages";
```

Then, in a host:

```nix
{ inputs, ... }:
{
  imports = [ inputs.nix-packages.nixosModules.balance ];

  services.balance = {
    enable = true;
    domain = "balance.example.org";
    openFirewall = true;
  };
}
```

By default, Postgres, the attachment folder, and Caddy with its certificate are on the host. Each secret option takes
a file path, never a value. [balance/README.md](balance/README.md) has all options. The settings of the lab are in
nix-config (`modules/services/balance`).

`finance/` has `services.finance` in the same way, with nightly dumps of its database.
[finance/README.md](finance/README.md) has the options and how to put a dump back.

## vGPU

`vgpu/` builds the NVIDIA vGPU driver for a host (`nixosModules.vgpu-host`) and a guest (`nixosModules.vgpu-guest`).
It holds only the build. The system gives the release, and the host adds NVIDIA's zip to its store, so the driver is
never built or cached here. [vgpu/README.md](vgpu/README.md) has the options.

## delegate-mcp

`delegate-mcp` is a local MCP server for a coding agent (Claude Code, Codex, OpenCode). The agent hands bulk reading to
cheaper models behind an OpenAI-compatible gateway such as Bifrost. The server reads the files itself, on the machine
it runs on, so the files do not use the agent's tokens. Only a short answer comes back. It has no values of the lab:
run it on the computer where the agent works, with the project directory as its working directory.

| Tool | Use |
| --- | --- |
| `list_models()` | The gateway's models. Private ones are marked. |
| `ask(prompt, paths=[], model=None, private=False, max_tokens=None)` | One task, with the files (or globs like `src/**/*.py`) it needs. |
| `map_files(prompt, paths, model=None, private=False)` | The same task on each file, in parallel. One answer per file. |
| `agent(task, model=None, private=False, max_steps=None, edits=False)` | The model finds the files itself, with read-only tools. For tasks where you cannot name the files. `edits=true` lets it propose a patch. |
| `agents(tasks, model=None, private=False, max_steps=None, edits=False)` | Up to 8 `agent` tasks in parallel. One result per task. |

Settings are environment variables:

| Variable | Meaning |
| --- | --- |
| `DELEGATE_BASE_URL` | Gateway base, for example `https://llm.example.com/v1`. Required. |
| `DELEGATE_API_KEY_FILE` | File with the key. Read at every call, so a new key works at once. Preferred. |
| `DELEGATE_API_KEY` | The key itself, when there is no file. |
| `DELEGATE_DEFAULT_MODEL` | Model used when the caller names none. |
| `DELEGATE_PRIVATE_MODELS` | Comma list of local models. `private=true` calls may use only these, and fail if the list is empty. |
| `DELEGATE_ROOTS` | Colon list of directories files may come from. Default: the working directory. A list with no directory (`:`) is an error. |
| `DELEGATE_MAX_FILE_BYTES` | Largest file. Default 524288. |
| `DELEGATE_MAX_TOTAL_BYTES` | Most bytes in one call. Default 2097152. |
| `DELEGATE_TIMEOUT` | Seconds for a whole gateway request, also when the gateway sends its answer slowly. Default 300. |
| `DELEGATE_CONCURRENCY` | Parallel gateway requests. Default 4. Read once, at the first request. |
| `DELEGATE_AGENT_MAX_STEPS` | Most model turns in one `agent` call. Default 20. A caller's `max_steps` can only be lower. |
| `DELEGATE_AGENT_TIMEOUT` | Seconds for a whole `agent` call. Default 900. |
| `DELEGATE_FALLBACK_MODELS` | Comma list of models to try in order when the chosen one gives HTTP 408, 429 or 5xx, or does not answer. A `private=true` call falls back only to the other private models. |
| `DELEGATE_CACHE` | `0` turns off the answer cache of `ask` and `map_files`. Default on. |
| `DELEGATE_CACHE_TTL` | Seconds a cached answer is used. Default 604800 (7 days). |
| `DELEGATE_NARSIL_COMMAND` | Command of a narsil-mcp code index, for example `narsil-mcp --git --call-graph`. Gives `agent` symbol tools. Default: none. |

What the server never reads:

| File | Why |
| --- | --- |
| Outside the roots | Paths and globs are resolved with `realpath`, so a symlink out of the roots is refused. The file is checked again after it is opened. |
| The key file (`DELEGATE_API_KEY_FILE`) | Refused by real path, and by name when the name is on this list. |
| Names: `*.env`, `.env*`, `.envrc`, `.npmrc`, `.pypirc`, `.pgpass`, `.netrc`, `.git-credentials`, `.vault-pass*`, `id_*`, `secret*`, `secrets*`, `credentials*`, `*-key`, `*_key`, `*.key` | Likely secrets. `secrets*.yaml` is refused too, even when sops encrypted. These names and the next row's hold for directories too, with everything under them. A directory that `DELEGATE_ROOTS` names is the exception: set it to work in a project called `secret-santa`. |
| Names: `*.kdbx`, `*.jks`, `*.keystore`, `*.p8`, `*.p12`, `*.pfx`, `*.pem`, `*.ppk`, `*.tfstate`, `*.tfstate.*`, `*.tfvars` | Keys, key stores and Terraform state. |
| Anything under `.aws/`, `.kube/`, `.docker/`, `.gnupg/`, `.ssh/`, `.git/`, `.password-store/`, `.config/gh/` | Likely secrets. |
| Binary files | A NUL byte in the first 8 KiB. |

Globs: `*` and `?` do not match a leading dot, and `**` does not enter dot directories (like the shell). The walk does
not follow directory symlinks and stops after 500 matches. A glob that reaches outside the roots reports only a count
("N matches outside the allowed roots"), never names. A name spelled the same always matches, so `app/[id]/page.tsx`
and `app/[id]/*.tsx` find the directory called `[id]`. A file is read at most up to the size limit plus one byte, so a
file that grows while it is read is still capped.

The `agent` tool gives the model three tools: `list_dir`, `grep` (a Python regular expression, with an optional file
name glob and a 20 second limit) and `read_file` (with a line range). They cannot write. They use the same rules as
`ask`: the roots, the secret names and directories, the key file and the size limits. `list_dir` and `grep` hide the
files that `read_file` would refuse, so a search does not show a secret's contents. When `grep` leaves something out (a
tree of over 50000 entries, a file over the size limit) its result and the end of the answer say so.
`DELEGATE_MAX_TOTAL_BYTES` is the budget of all tool results in one call, and one result is cut at 32 KiB. At the step
limit the model must answer with what it found. The model decides what to read, so use `private=true` when the project
holds code that must not reach a hosted model.

| Feature | What it does |
| --- | --- |
| Patch proposals | With `edits=true` the model also has `propose_edit(path, old, new)`. `old` must occur once in the file. The edits come back as a unified diff after the answer. Nothing is written to disk. Files `read_file` refuses cannot be edited. |
| Code index | With `DELEGATE_NARSIL_COMMAND`, the model also has `find_symbols`, `get_symbol_definition`, `find_references` and `impact_of`. narsil-mcp starts once, at the first `agent` call, and indexes the first root. It reads files itself, so lines that name a refused file are dropped, and a definition from a refused file is withheld. The first index takes a while; until then the tools tell the model to use `grep`. |
| Citation check | Every `path:line` in an answer is checked: the file must be one the server may read and must hold that line. Bad ones are listed after the answer. |
| Fallbacks | A call stays on the model it fell back to, so an agent does not ask a rate-limited model at every turn. The answer shows the models tried, for example `free/a -> free/b`. |
| Answer cache | `ask` and `map_files` answers are kept in `$XDG_CACHE_HOME/delegate-mcp` (mode 600). The key holds the model, the prompt and the file contents, so a changed file is asked again. Only whole answers from the chosen model are kept: not a fallback's, and not one that was cut off, which ends with a line that says so. File contents are not stored, but answers can quote them. `agent` is not cached. |

Files over a size limit are skipped. Every refusal and skip is listed at the end of the answer. Gateway errors come
back as a tool error with the HTTP status and a short body. The key is never logged or put in a message.

## nixpkgs

This repo pins its own nixpkgs and nix-config doesn't make it follow nix-config's. A cache hit needs the same
derivation, so the packages a host asks for have to come from this repo's nixpkgs, as CI built them. The cost is a
second nixpkgs in the MCP VM's closure.

If a nixpkgs update breaks one group (say KiCad) while another needs it, that group can move to a repo of its own with
its own pin; the directories are laid out for that.

## CI and the cache

Two workflows. Both end in a job named `checks-passed`, which fails when any other job fails.

| Workflow | Runs on | Does | Time |
|---|---|---|---|
| `checks.yml` | each pull request | evaluates every output, builds the checks in `.github/ci.json` `quick` | a few minutes |
| `release.yml` | each push to `main`; by hand on a branch | builds every check, each in its own job (the one for aarch64 on an ARM runner). On `main` it pushes what built to the cache | under an hour from the cache, KiCad from source takes longer |

A pull request runs only the fast checks. A package that evaluates but does not build fails on `main`. To build
everything before a merge, start `release.yml` on the branch:

```bash
gh workflow run release.yml --ref <branch>
```

The upstream and flake.lock pull requests start `release.yml` themselves.

`.github/ci.json`:

| Key | Holds |
|---|---|
| `quick` | the checks a pull request builds. Keep them to a few minutes. |
| `freeDisk.checks` | the checks whose closures outgrow the runner's free disk (KiCad, Ghidra). Only their jobs delete the runner's preinstalled tools, which takes two to three minutes. Add a check here when its job runs out of disk. |

The cache is `https://cache.peacocks.me/ci` (nix-config's `modules/services/cache`). Only runs on `main` push to it: a
branch's build is made again after the merge. A failed push is a warning. Without the `ATTIC_TOKEN` secret nothing is
pushed. With the `ATTIC_PUBLIC_KEY` variable the jobs also pull from it, so only what changed rebuilds.

Pushes to `main` are what nix-config uses: its `flake.lock` pins a commit of `main`, and its own weekly lock update
moves it forward.

## Upstream updates

Every Monday `upstream.yml` checks each package in `upstream.toml` against its upstream (npm, PyPI, GitHub releases,
or the newest commit of a branch) and lists them all in the job summary. It takes the newest one that has been out for
7 days, so a release that is pulled or found to be malicious in its first days is not packaged. Altirix's own projects
(Balance, Finance, Switchboard, ContextHole) don't wait. For a fix that can't
wait, bump the package by hand: the check never proposes an older version than the packaged one. Behind ones get:

- a pull request on `upstream/<package>`, for those nix-update can bump (REA, KiCad MCP Pro, agentgateway, the npm
  servers, whose `package-lock.json` moves to the release's commit too). CI builds it; a patch that no longer applies
  or a dependency that moved fails there, and gets fixed on the branch.
- an issue labelled `upstream`, for the rest: KiCad master (moves with kicad-python), Ghidra (its ARCompact patches),
  KiCadRoutingTools (a cargo hash of its own), fdfdb (data that may change format), Balance and Finance (a pnpm deps hash
  that moves with the lockfile).

Both are refreshed, not duplicated, when upstream moves again. A pull request's branch is only refreshed while it holds
nothing but the check's own commit. Once someone commits to it or amends it, the check leaves it alone and says so in
the job summary. After it is merged and the branch is deleted, the next run opens a new one. To check now:

```sh
gh workflow run upstream.yml
```

To only list the versions, add `-f dry-run=true`, or run it locally:

```sh
python3 .github/scripts/upstream.py --dry-run
```

Repository settings this needs:

- Secret `ATTIC_TOKEN` in an environment `cache` that only opens for `main`, and variable `ATTIC_PUBLIC_KEY`, as in
  nix-config.
- Settings, Actions, General: "Allow GitHub Actions to create and approve pull requests", for the weekly lock update
  and the upstream bumps.
