# nix-packages

The packages [nix-config](https://github.com/Altirix/nix-config) runs that nixpkgs lacks or has too old: KiCad's
development branch and the MCP server built against it, REA with its Ghidra, the smaller MCP servers, and Balance with
its NixOS module. They build
here, on their own CI, and land in the lab's attic cache, so nix-config's hosts and checks pull them instead of
compiling KiCad on every change.

## Layout

```
flake.nix       packages.x86_64-linux.*, nixosModules.balance, and checks: every package, Balance's checks, lint
packages.nix    every package and what it's built with
kicad/          kicad-master, kicad-mcp-pro (+ its Python set, kicad-python), kicad-routing-tools
rea/            rea, rea-static, ghidra (12.2 with ARCompact)
mcp/            digikey-mcp, fdfdb, jlcpcb-mcp, mcp-searxng, paperless-mcp, supergateway
web/            agentgateway
balance/        balance-server, balance-web, the NixOS module services.balance, its checks and VM test (README.md)
checks/         the lint check: deadnix, statix, shellcheck, ruff, actionlint, doc links
upstream.toml   where each package's new releases come from (.github/workflows/upstream.yml)
.github/        CI (workflows/checks.yml), the weekly upstream check and flake.lock pull request, Dependabot
```

What has to move together lives in one directory: `kicad-master` and kicad-python share KiCad's API definitions, and
REA checks the Ghidra version it gets. Each `.nix` file says where its source comes from and how to bump it.

## Building

```sh
nix build .#kicad-master
nix flake check
```

## Balance from nix-config

`balance/` also has a NixOS module, `services.balance`, with this flake's builds as its default packages. In
nix-config's `flake.nix`, the input it already has:

```nix
inputs.nix-packages.url = "github:Altirix/nix-packages";
```

Then in a host. nix-config runs it behind its edge host, which holds the name and the certificate, so Caddy on the
Balance host is only the file server (nix-config's `modules/services/balance`):

```nix
{ inputs, ... }:
{
  imports = [ inputs.nix-packages.nixosModules.balance ];

  services.balance = {
    enable = true;
    domain = "balance.example.org";
    https = false;
    # The address the edge connects from.
    trustedProxies = [ "10.0.0.1" ];
    trustedProxyHops = 2;
  };
}
```

On a host that faces the internet itself, `domain` and `openFirewall = true` are enough: Caddy gets the certificate.
Postgres, the attachment folder and Caddy are on the host by default. Every secret option takes a file path, never a
value. [balance/README.md](balance/README.md) has the options, an external Postgres or S3 store, backups and what was
proven.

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

## Upstream updates

Every Monday `upstream.yml` checks each package in `upstream.toml` against its upstream (npm, PyPI, GitHub releases,
or the newest commit of a branch) and lists them all in the job summary. Behind ones get:

- a pull request on `upstream/<package>`, for those nix-update can bump (REA, KiCad MCP Pro, agentgateway, the npm
  servers, whose `package-lock.json` moves to the release's commit too). CI builds it; a patch that no longer applies
  or a dependency that moved fails there, and gets fixed on the branch.
- an issue labelled `upstream`, for the rest: KiCad master (moves with kicad-python), Ghidra (its ARCompact patches),
  KiCadRoutingTools (a cargo hash of its own), fdfdb (data that may change format) and Balance (a pnpm deps hash that
  moves with its lockfile).

Both are refreshed, not duplicated, when upstream moves again. To check now:

```sh
gh workflow run upstream.yml
```

Or locally, without touching GitHub:

```sh
python3 .github/scripts/upstream.py --dry-run
```

Repository settings this needs:

- Secret `ATTIC_TOKEN` and variable `ATTIC_PUBLIC_KEY`, as in nix-config.
- Settings, Actions, General: "Allow GitHub Actions to create and approve pull requests", for the weekly lock update
  and the upstream bumps.
