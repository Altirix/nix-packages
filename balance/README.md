# Balance on NixOS

[Balance](https://github.com/Altirix/balance) is a self-hosted bill splitting app. This directory builds its server
and web app from a pinned commit of that repository, and has a NixOS module for it, `services.balance`, exported as
`nixosModules.balance`. Docker Compose
([deploy/README.md](https://github.com/Altirix/balance/blob/HEAD/deploy/README.md) of
Altirix/balance) stays the way to run Balance on other systems.

**No NixOS host has run this module yet.** The packages build and run. A full NixOS system with the module builds, and
a VM test of it passed. See [What was proven](#what-was-proven) before you rely on it.

| File                                    | What it is                                                                    |
| --------------------------------------- | ----------------------------------------------------------------------------- |
| `default.nix`                           | The source (commit and hash), the pnpm deps hash, and how to bump them.       |
| `pnpm-deps.nix`                         | The pnpm store, one fixed-output fetch shared by the server and the web app.  |
| `server.nix`                            | `balance-server`: the API, the worker, the migration job and `balance-admin`. |
| `prune-node-modules.sh`                 | Cuts the server's `node_modules` down to what it runs.                        |
| `web.nix`                               | `balance-web`: the web app's static files.                                    |
| `module.nix`                            | The NixOS module.                                                             |
| `caddy.nix`                             | The Caddy site, cut from upstream's `config/Caddyfile`.                       |
| `checks.nix`                            | The smoke, module and assertion checks (flake checks, so CI runs them).       |
| `smoke.nix`, `smoke.sh`                 | The smoke test in the build sandbox.                                          |
| `forwarded-for.nix`, `forwarded-for.sh` | The `X-Forwarded-For` Caddy gives the API, alone and behind a proxy.          |
| `vm.nix`                                | The NixOS VM test. Not a flake check: `nix build -L .#balance-vm-test`.       |

## What you get

| Piece                     | What it is                                                                                                |
| ------------------------- | --------------------------------------------------------------------------------------------------------- |
| `balance-migrate.service` | One-shot job. Applies the database migrations. The API and the worker start after it.                     |
| `balance-api.service`     | The HTTP API on `127.0.0.1:8787`. It counts as started once `/v1/healthz` answers.                        |
| `balance-worker.service`  | Recurring bills, exchange rates, retention, and attachment clean up.                                      |
| `services.postgresql`     | A local database `balance` with a role `balance`. Peer login over the unix socket, so no password exists. |
| `/var/lib/balance/files`  | Attachment files, with the API's `filesystem` driver. The API and the worker share it.                    |
| `services.caddy`          | A virtual host for your domain. It serves the web app and sends `/v1` to the API.                         |
| `balance-admin`           | The operator tool on the system path. It runs as the service user with the service settings.              |

The units run as the system user `balance`. They have a strict sandbox: a read-only system, no capabilities, private
`/tmp`, a system call filter, and no access to home folders. `MemoryDenyWriteExecute` is off on purpose. Node compiles
JavaScript at run time, and it crashes with that setting on. This was tested with the kernel switch that systemd uses.

Secrets are files. systemd hands each file to the unit as a credential (`LoadCredential`). A small start script turns
it into the variable the app reads. No secret goes into the Nix store or into a unit file. The files work with
sops-nix and agenix.

The firewall stays closed unless you set `openFirewall = true`.

## Minimal host configuration

The repository's [README](../README.md#balances-nixos-module) shows the flake input and the import. Then, in a host's
configuration:

```nix
{
  services.balance = {
    enable = true;
    domain = "balance.example.org";
    openFirewall = true;
  };
}
```

That is all for a single host. Postgres, the file folder, and Caddy are set up for you. Caddy gets a certificate for
the domain, so the domain must point to the host.

Do not make the `nix-packages` input follow your `nixpkgs`. The packages are built and checked with the nixpkgs this
flake pins. A different nixpkgs means a different build, which no check here covered and no binary cache holds.

### Other systems

This flake builds the packages for `x86_64-linux` only. On another system the module stops with a message that says
so. Build them with your own nixpkgs and set both options:

```nix
{ inputs, pkgs, ... }:
let
  balance = pkgs.callPackage "${inputs.nix-packages}/balance" { };
in
{
  services.balance = {
    package = balance.balance-server;
    webPackage = balance.balance-web;
  };
}
```

No such build was tried. The hash of the pnpm store in `default.nix` may differ on another system, because pnpm
fetches the binaries of the build's platform.

## Options

| Option                            | Default                        | Meaning                                                                                 |
| --------------------------------- | ------------------------------ | --------------------------------------------------------------------------------------- |
| `enable`                          | `false`                        | Turns Balance on.                                                                       |
| `domain`                          | none                           | The public host name. Required.                                                         |
| `baseUrl`                         | `https://<domain>`             | The site address in the join links of `balance-admin`.                                  |
| `package`, `webPackage`           | this flake's builds            | The server and the web files. Point them at other builds to use another cache.          |
| `listen.host`, `listen.port`      | `127.0.0.1`, `8787`            | Where the API listens. The API takes no unix socket.                                    |
| `trustedProxyHops`                | `1`                            | Proxies in front of the API. Add one for each proxy in front of Caddy.                  |
| `trustedProxies`                  | `[ ]`                          | Addresses of the proxies in front of Caddy. See "Behind another proxy".                 |
| `https`                           | `true`                         | `false`: Caddy serves plain HTTP on port 80, for a proxy in front that holds the name.  |
| `groupCreation`                   | `open`                         | `operator`: only `balance-admin groups create` makes groups.                            |
| `limitsFile`                      | the package's `limits.json`    | Rate limits, quotas, caps, retention.                                                   |
| `logLevel`                        | `info`                         | Log level of the API and the worker.                                                    |
| `database.createLocally`          | `true`                         | Local Postgres with peer login.                                                         |
| `database.urlFile`                | none                           | File with a full `DATABASE_URL`, for an existing Postgres.                              |
| `storage.createLocally`           | `true`                         | Files in `/var/lib/balance/files`.                                                      |
| `storage.path`                    | read only                      | Where those files are, for a backup.                                                    |
| `storage.s3.*`                    | none                           | `endpoint`, `bucket`, `region`, `accessKeyFile`, `secretKeyFile` for an S3 store.       |
| `reverseProxy`                    | `caddy`                        | `none` leaves the proxy to you.                                                         |
| `openFirewall`                    | `false`                        | Opens TCP 80 for Caddy, and with `https` TCP 443 and UDP 443.                           |
| `rates.*`                         | as `config/worker.env.example` | `enable`, `providerUrl`, `referenceProvider`, `fallback`, `backfillDays`, `publishUtc`. |
| `scan.provider`                   | `null`                         | `ollama` or `anthropic`. Off by default.                                                |
| `scan.ollama.*`                   | local Ollama                   | `configureService`, `host`, `port`, `model`.                                            |
| `scan.anthropic.*`                | none                           | `apiKeyFile`, `model`.                                                                  |
| `api.settings`, `worker.settings` | `{}`                           | More environment keys from upstream's example env files. Never secrets.                 |
| `environmentFile`                 | none                           | An extra env file, for settings that must stay out of the store.                        |
| `webRoot`, `caddySite`            | read only                      | The web files and the generated Caddy site, for your own proxy.                         |

The module stops the build with a clear message on a wrong combination. Examples: an external database without
`database.urlFile`, S3 without its key files, the hosted scan without a key file, or a hop count that does not match
`trustedProxies`.

## Secrets with sops-nix

The services read secret files as root through systemd, so the default owner `root` and mode `0400` are fine.

```nix
{
  sops.secrets.balance-database-url = { };
  sops.secrets.balance-s3-access = { };
  sops.secrets.balance-s3-secret = { };

  services.balance = {
    database.createLocally = false;
    database.urlFile = config.sops.secrets.balance-database-url.path;
    storage.createLocally = false;
    storage.s3 = {
      endpoint = "http://127.0.0.1:3900";
      accessKeyFile = config.sops.secrets.balance-s3-access.path;
      secretKeyFile = config.sops.secrets.balance-s3-secret.path;
    };
  };
}
```

The database file holds one line, for example `postgres://balance:the-password@db.lan:5432/balance`.

## Secrets with agenix

```nix
{
  age.secrets.anthropic-api-key.file = ../secrets/anthropic-api-key.age;

  services.balance.scan = {
    provider = "anthropic";
    anthropic.apiKeyFile = config.age.secrets.anthropic-api-key.path;
  };
}
```

## An existing Postgres

Make a role and a database for Balance on that server. Then put the full URL with its password in a secret file and
set `database.createLocally = false` and `database.urlFile`. The migration job runs at every start and applies only
what is missing.

A local Postgres that you already run with `services.postgresql` needs nothing extra. The module adds the database
`balance` and the role `balance` to it with `ensureDatabases` and `ensureUsers`.

## An existing S3 store

Set `storage.createLocally = false` and the `storage.s3` options. Make a user that may use only the bucket, as in "The
attachment bucket and its user" of upstream's deploy/README.md. Garage (`services.garage`) and SeaweedFS work as local
stores. MinIO is no longer in nixpkgs from 26.11 on, so this module does not set it up.

## Behind another proxy

An edge host, a load balancer or a CDN may hold the public name and its certificate. Caddy then stays on the Balance
host as the file server: it serves the web app with its headers and sends `/v1` to the API, over plain HTTP, and the
proxy in front does the rest.

```nix
{
  services.balance = {
    enable = true;
    domain = "balance.example.org";
    https = false;
    trustedProxies = [ "192.0.2.1" ];
    trustedProxyHops = 2;
  };

  networking.firewall.allowedTCPPorts = [ 80 ];
}
```

- `https = false`: Caddy answers for the domain on port 80 and asks for no certificate. The browser still needs https,
  so the proxy in front must serve it.
- `trustedProxies`: the addresses the proxy connects from. Caddy keeps the `X-Forwarded-For` of these addresses and
  adds the proxy's address to it. It still replaces the header of every other address. Without this, every user has
  the proxy's address, and all share one rate limit.
- `trustedProxyHops = 2`: Caddy and one proxy. The API takes the second address from the right, which is the client
  the proxy saw. Add one for each further proxy, and list them all.

The proxy in front must send the client's address in `X-Forwarded-For` and replace what the client sent. It must pass
the `Host` header on, must not buffer `/v1/groups/*/stream` (the API sends `X-Accel-Buffering: no` for nginx), and
must take a body of 21 MB for the receipt scan. It should add no headers of its own: Caddy sends them all.

Open port 80 only to the proxy, in the firewall or on the network. A client that reaches Caddy directly gets plain
HTTP, and all such clients share one rate limit.

## Your own reverse proxy

Set `reverseProxy = "none"`. Then your proxy must do what upstream's `config/Caddyfile` does:

- Serve `services.balance.webRoot` as the site root. Send unknown paths to `/index.html`.
- Send `/v1/*` to `listen.host:listen.port`. Set `X-Forwarded-For` to the client address and drop the one the client
  sent.
- Never buffer or compress `/v1/groups/*/stream`. It is a Server-Sent Events stream that stays open up to an hour.
- Refuse a `/v1` body over 3 MB, except `POST /v1/groups/<id>/scan`, which may be 21 MB.
- Send the headers of `config/security-headers.caddy` on every answer: the CSP, `Permissions-Policy`,
  `Referrer-Policy: no-referrer`, `X-Content-Type-Options: nosniff`, HSTS, and `Cross-Origin-Opener-Policy:
  same-origin`.
- Cache `/assets/*` and `/ocr/*` for a year (immutable). `/ocr/` holds the on-device receipt reader: the PaddleOCR
  models, the ONNX Runtime files, and the Tesseract files, about 32 MB in versioned folders. Send `no-cache` for `/`,
  `/index.html`, `/sw.js`, and `/manifest.webmanifest`. Send `no-store` for `/g` and `/g/*`.
- Send no `Cross-Origin-Embedder-Policy`. The app does not use it.
- Keep no access log with client addresses, or decide that on purpose.

Set `trustedProxyHops` to the number of proxies in front of the API. Another Caddy can `import` the file in
`services.balance.caddySite` inside its own site block.

## Receipt scan on an NVIDIA card (T4)

The module turns on `services.ollama` on the same host and pulls the model. The card needs the NVIDIA driver and a
CUDA build of Ollama. The old option `services.ollama.acceleration` is gone in this nixpkgs: choose the package
instead.

```nix
{ config, pkgs, ... }:
{
  nixpkgs.config.allowUnfree = true;

  hardware.graphics.enable = true;
  services.xserver.videoDrivers = [ "nvidia" ];
  hardware.nvidia = {
    open = true; # the T4 is a Turing card, which the open kernel module supports
    package = config.boot.kernelPackages.nvidiaPackages.stable;
    nvidiaPersistenced = true;
  };

  services.ollama.package = pkgs.ollama-cuda;

  services.balance.scan = {
    provider = "ollama";
    ollama.model = "qwen2.5vl:7b";
  };
}
```

The CUDA build of Ollama is not in the public NixOS cache, so the host compiles it once. The T4 has 16 GB of memory, so
a 7B or 12B vision model fits. Run the evaluation in upstream's deploy/README.md before you trust a model. Ollama
listens on `127.0.0.1` only. It has no login, so keep it there.

With `scan.ollama.configureService = false`, the module uses an Ollama at `scan.ollama.host` and `port` that you run
elsewhere.

## Run balance-admin

Run it as root. It starts a short unit as the user `balance`, with the API's settings and credentials:

```sh
sudo balance-admin groups list
```

```sh
sudo balance-admin groups create --name "Flat 3" --currency EUR --member Ana --member Ben
```

```sh
sudo balance-admin stats
```

`groups create` prints the join link once. The link starts with `baseUrl`: the wrapper passes it as `--base-url`,
unless you give one yourself. With `groupCreation = "operator"` this is the only way to make a group.

## Backups

Back up two things together: the database and the attachment files. A row without its file shows "not found" in the
app.

```nix
{
  services.postgresqlBackup = {
    enable = true;
    databases = [ "balance" ];
    startAt = "*-*-* 03:15:00";
  };

  services.restic.backups.balance = {
    paths = [ "/var/backup/postgresql" config.services.balance.storage.path ];
    repository = "/mnt/backup/balance";
    passwordFile = config.sops.secrets.restic-password.path;
    timerConfig.OnCalendar = "*-*-* 03:45:00";
  };
}
```

With an S3 store, back up the bucket instead of the folder, for example with `rclone sync`. Caddy keeps its
certificates in `/var/lib/caddy`. Caddy gets new ones on its own, so a backup of that folder is optional.

To restore, stop `balance-api` and `balance-worker`. Restore the dump with `pg_restore` and the folder with its owner
`balance`. Then start the units again.

## Upgrades and rollbacks

A new Balance commit lands here first (`default.nix` says how to bump it). The flake of your host then moves its
`nix-packages` input forward and switches:

```sh
nix flake update nix-packages
```

```sh
sudo nixos-rebuild switch --flake .#<host>
```

The migration job runs before the new API starts. Migrations only go forward. A rollback to an older generation runs
older code on the newer schema, which may fail. So take a database dump before an upgrade that has new migrations.
Roll back the code with `nixos-rebuild switch --rollback`. Restore the dump if the older code does not start.

## Checks

```sh
nix build .#balance-server .#balance-web
```

```sh
nix build -L .#checks.x86_64-linux.balance-smoke-open
```

| Check                                                                       | What it does                                                                                                                                                                                                                                                                                                                                                                              |
| --------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `balance-server`, `balance-web`                                             | The packages build.                                                                                                                                                                                                                                                                                                                                                                       |
| `balance-smoke-open`, `balance-smoke-operator`                              | In the build sandbox: Postgres on a socket with peer login, the migrations, the API, Caddy with the generated site, the web page and its CSP, the reader files under `/ocr/` with their cache rule and headers and no `Cross-Origin-Embedder-Policy`, the 3 MB body limit, `balance-admin groups create`, a join through the API, and one worker tick. Once for each group creation mode. |
| `balance-forwarded-for`                                                     | In the build sandbox: Caddy with the generated site, and a stand-in for the API that answers with the `X-Forwarded-For` it got. Alone, Caddy replaces the header a client sent. Behind a proxy, it keeps the proxy's header and adds the proxy's address, and still replaces the header of anyone else.                                                                                   |
| `balance-module-local`, `balance-module-external`, `balance-module-proxied` | Three host configurations: all on the host, external services, and Caddy behind a proxy. Evaluates each whole system, checks the unit files hold no secret, and checks the Caddy config with `caddy adapt` (behind a proxy: port 80 only, no certificate, the proxy trusted).                                                                                                             |
| `balance-assertions`                                                        | Wrong combinations fail with the module's message.                                                                                                                                                                                                                                                                                                                                        |
| `balance-vm-test` (not a check)                                             | A NixOS VM: boots, migrates, answers through Caddy, `balance-admin`, a join, and the worker. Needs KVM.                                                                                                                                                                                                                                                                                   |

Each check is a CI job, like the packages. The VM test is not: without KVM it took 11 minutes and 34 seconds, and the
API's start took more than a minute. On real hardware it takes seconds, but a very slow host may need a longer
`TimeoutStartSec` on `balance-api.service`.

## What was proven

These ran on one Linux machine with Nix and no KVM, on the commit `default.nix` pins. No NixOS host was deployed.

| Claim                                                                                                                 | State                                           |
| --------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------- |
| The source fetch, the pnpm fetch, the server, and the web app build, with no network in the build                     | Proven                                          |
| The server runs: migrations, API, worker, `balance-admin`, against a real Postgres over a unix socket with peer login | Proven (smoke checks)                           |
| The Caddy site from `config/Caddyfile` loads in Caddy and serves the CSP, cache rules, reader files, and body limit   | Proven (smoke checks)                           |
| A NixOS system with the module builds, with local and with external services                                          | Proven                                          |
| Behind a proxy, Caddy hands the API the client's address the proxy saw, and nobody else can set it                    | Proven (`balance-forwarded-for`)                |
| Caddy behind a real proxy on another host: https at the proxy, the live stream through it                             | Proven with nginx (Altirix/nix-config).         |
| The module's assertions                                                                                               | Proven                                          |
| The units start in a booted NixOS with their sandbox: migrations, API, worker, Caddy, `balance-admin`, a join         | Proven once, on an earlier commit (VM test)     |
| Node fails with `MemoryDenyWriteExecute`                                                                              | Proven with the kernel switch, not with systemd |
| Caddy gets a real certificate, HTTP/3, the firewall                                                                   | Not proven                                      |
| sops-nix and agenix files, an external Postgres or S3 store                                                           | Not proven. Only evaluated.                     |
| The Ollama scan on a GPU, the hosted scan                                                                             | Not proven                                      |
| Backups, restore, upgrades, rollbacks                                                                                 | Not proven                                      |
