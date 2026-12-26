# Working on nix-packages

Packages and NixOS modules that nixpkgs lacks, for Altirix/nix-config and anyone else. README.md has the layout, CI, the
cache and the upstream check. Read the README of the directory you touch, and its file in `claude/` if it has one: what
was tested, how to test again, what is open. This repo is public.

## Where things go

- No value of the lab: no address, name, domain or secret of it. Examples use `example.com` and `192.0.2.0/24`. The
  lab's settings go in Altirix/nix-config.
- `packages.nix` lists every package. What has to move together lives in one directory: KiCad with kicad-python, REA with
  Ghidra.
- Each package's `.nix` file says where its source comes from and how to bump it. A new one also gets an entry in
  `upstream.toml`.
- Switchboard and ContextHole are flake inputs with their own modules. Fix them in their own repos.

## Before a pull request

```sh
nix flake check --no-build
nix build -L .#checks.x86_64-linux.lint
nix build -L .#<package>
```

- `git add` new files first, nix doesn't see them otherwise.
- A pull request builds only the `quick` checks of `.github/ci.json`. A package that does not build fails on `main`, so
  build what you changed, or start `release.yml` on the branch.
- Keep KiCad and Ghidra out of a rebuild unless the change is about them: they compile from source.
- The checks mostly only build. A changed MCP server is called for real in nix-config's `mcp` test: try it there with
  `--override-input nix-packages path:<this checkout> --no-write-lock-file`.
- `balance-vm-test` and `finance-vm-test` are no checks, so CI doesn't run them. Build them after a change to
  their module or a bump.
- The pull request follows `.github/pull_request_template.md`.

## Rules

- Docs change in the same commit as the code, and say what is true now.
- Write short, plain sentences, without em dashes. A comment says why, not what.
- Commit a repair of an `upstream/<package>` branch as yourself, not as the actions bot: then the upstream check leaves
  the branch alone.
- `.github/scripts/upstream.py` without `--dry-run` changes the checkout and opens pull requests.
- nix-config pins a commit of `main` here. After the merge, its `flake.lock` has to move before a host gets the change.
