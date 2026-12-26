# Balance packaging: handoff

Read `balance/README.md` first. This file has what a new session needs and a human does not.

Last update: 2026-12-26.

## Rules from the owner

| Rule | Detail |
| --- | --- |
| Generic packaging | `balance/` has no values of the lab. Names, addresses, the edge, and backups of the lab are in nix-config (`modules/services/balance`). |
| Documents | Simplified English, loosely ASD-STE100 (about 80%). Short, direct sentences. No filler. No em dashes. |
| Notes for Claude | Only in this folder. The README files are for humans. |

## State

| Item | Value |
| --- | --- |
| Pinned Balance commit | See `balance/default.nix`. |
| Consumer | nix-config, behind its edge host: `https = false`, `trustedProxies`, `trustedProxyHops = 2`. |
| Real deploy | The lab's `balance` VM runs the module, behind the edge host. |
| Other systems | Only `x86_64-linux` is built. The module stops with a message on other systems. |

## What was proven

All runs were in a cloud container without KVM, on the pinned commit.

| Claim | State |
| --- | --- |
| The source fetch, the pnpm fetch, the server, and the web app build without network in the build | Proven |
| Migrations, API, worker, and `balance-admin` run on a real Postgres with peer login on a unix socket | Proven (smoke checks) |
| The Caddy site from `config/Caddyfile` serves the CSP, cache rules, reader files, and body limit | Proven (smoke checks) |
| A NixOS system with the module evaluates: all local, external services, behind a proxy | Proven (module checks) |
| The assertions of the module | Proven |
| The units start in a booted NixOS with their sandbox. `balance-admin groups create` uses `baseUrl`. | Proven (`balance-vm-test`, 2026-12-06, emulation) |
| Behind a proxy, Caddy gives the API the client address that the proxy saw. No other client can set it. | Proven (`balance-forwarded-for`) |
| Caddy behind nginx on a different host: https at nginx, the live stream, a limit for each client | Proven in the `balance` check of nix-config (emulation) |
| Node fails with `MemoryDenyWriteExecute` | Proven with the kernel switch, not with systemd |
| A real certificate for Caddy, HTTP/3 | Not proven. The lab's VM serves plain HTTP behind its edge. |
| agenix files, an external Postgres, an S3 store | Not proven. Only evaluated. |
| The Ollama scan on a GPU, the hosted scan | Not proven |
| An update from 0.8.0 to 0.9.0 dumps the database first, and the dump restores | Proven (`balance-vm-test`, 2026-12-26, emulation) |
| The database moves from the role `balance` to `balance-migrate` on update. The API, the worker, a restore, and the limited rights work after it. | Proven (`balance-vm-test`, 2026-12-26, emulation) |
| Only Caddy, `root`, and the app reach the API port, with the iptables firewall (`loopback-guard.nix`) | Proven (`balance-vm-test`) |
| The same rule with `networking.nftables.enable`, which the lab's VM uses | Proven (`finance-vm-test`, 2026-12-26, emulation) |
| Rollbacks to a module from before 2026-12-26, backups of the attachment files | Not proven |
| A build on a system that is not `x86_64-linux` | Not tried. The pnpm store hash can differ. |

## How to run the checks in a cloud session

| Step | Command or note |
| --- | --- |
| Get the public key of the cache | Read it from a `checks` job log: `gh api repos/altirix/nix-packages/actions/jobs/<job id>/logs`. Find `extra-trusted-public-keys`. |
| Use the cache | Add `--option extra-substituters https://cache.peacocks.me/ci --option extra-trusted-public-keys <key>`. Keep signature checks on. |
| Run one check | `nix build -L .#checks.x86_64-linux.balance-forwarded-for` |
| Let a fetch in the sandbox use the network | Add `--option extra-sandbox-paths /root/.ccr/ca-bundle.crt`. Without it, the pnpm fetch stops at `downloaded 0`: the proxy of the session signs TLS again. |
| Get a source hash without the GitHub tarball | `git archive <rev> \| tar -x -C <dir>/source`, then `nix hash path <dir>/source` and `nix store add --name source <dir>/source`. |
| Run the VM test without KVM | `nix build -L .#balance-vm-test --option system-features "nixos-test kvm benchmark big-parallel"`. It takes about 10 minutes, and builds the release before the pinned one too. |
| Try a change in nix-config before a push | In nix-config: `--override-input nix-packages path:<this checkout> --no-write-lock-file` |

Without KVM, the start of the API can take more than one minute. A slow host can need a longer `TimeoutStartSec` on
`balance-api.service`.

## Open

| Item | Detail |
| --- | --- |
| The tag v0.9.0 | The pinned commit is upstream's `main` with the 0.9.0 notes, from before the tag. When the tag is there, compare its commit with `default.nix`. |
| `config/Caddyfile` changes upstream | `balance/caddy.nix` stops the build when a line that it replaces is gone. Then update `caddy.nix`. |
