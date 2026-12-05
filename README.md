# nix-packages

The packages [nix-config](https://github.com/Altirix/nix-config) runs that nixpkgs lacks or has too old: KiCad's
development branch and the MCP server built against it, REA with its Ghidra, and the smaller MCP servers. They build
here, on their own CI, and land in the lab's attic cache, so nix-config's hosts and checks pull them instead of
compiling KiCad on every change.

## Layout

```
flake.nix       packages.x86_64-linux.*, and checks: every package plus lint
packages.nix    every package and what it's built with
kicad/          kicad-master, kicad-mcp-pro (+ its Python set, kicad-python), kicad-routing-tools
rea/            rea, rea-static, ghidra (12.2 with ARCompact)
mcp/            digikey-mcp, fdfdb, jlcpcb-mcp, mcp-searxng, paperless-mcp, supergateway
web/            agentgateway
checks/         the lint check: deadnix, statix, shellcheck, ruff, actionlint, doc links
.github/        CI (workflows/checks.yml), the weekly flake.lock pull request, Dependabot for actions
```

What has to move together lives in one directory: `kicad-master` and kicad-python share KiCad's API definitions, and
REA checks the Ghidra version it gets. Each `.nix` file says where its source comes from and how to bump it.

## Building

```sh
nix build .#kicad-master
nix flake check
```

## nixpkgs

This repo pins its own nixpkgs and nix-config doesn't make it follow nix-config's. A cache hit needs the same
derivation, so the packages a host asks for have to come from this repo's nixpkgs, as CI built them. The cost is a
second nixpkgs in the MCP VM's closure.

If a nixpkgs update breaks one group (say KiCad) while another needs it, that group can move to a repo of its own with
its own pin; the directories are laid out for that.

## CI and the cache

`checks.yml` lists `checks.x86_64-linux` from the flake and builds each in its own job, then pushes what built to
`https://cache.peacocks.me/ci` (nix-config's `modules/services/cache`). Without the `ATTIC_TOKEN` secret it builds
and pushes nothing; with the `ATTIC_PUBLIC_KEY` variable it also pulls from the cache, so only what changed rebuilds.

Pushes to `main` are what nix-config uses: its `flake.lock` pins a commit of `main`, and its own weekly lock update
moves it forward.

Repository settings this needs:

- Secret `ATTIC_TOKEN` and variable `ATTIC_PUBLIC_KEY`, as in nix-config.
- Settings, Actions, General: "Allow GitHub Actions to create and approve pull requests", for the weekly lock update.
