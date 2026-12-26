# Balance on NixOS

[Balance](https://github.com/Altirix/balance) is a self-hosted bill splitting app. This directory builds its server
and its web app from a pinned commit. It also has a NixOS module, `services.balance`. The flake exports the module as
`nixosModules.balance`.

On other systems, use Docker Compose
([deploy/README.md](https://github.com/Altirix/balance/blob/HEAD/deploy/README.md) of Altirix/balance).

No production host runs this module yet.

| File                                    | What it is                                                                    |
| --------------------------------------- | ----------------------------------------------------------------------------- |
| `default.nix`                           | The source (commit and hash), the pnpm deps hash, and how to bump them.       |
| `pnpm-deps.nix`                         | The pnpm store, one fixed-output fetch shared by the server and the web app.  |
| `server.nix`                            | `balance-server`: the API, the worker, the migration job and `balance-admin`. |
| `prune-node-modules.sh`                 | Cuts the server's `node_modules` down to what it runs.                        |
| `web.nix`                               | `balance-web`: the web app's static files.                                    |
| `module.nix`                            | The NixOS module.                                                             |
| `backup.sh`                             | The dump of the database before its migrations.                               |
| `caddy.nix`                             | The Caddy site, cut from upstream's `config/Caddyfile`.                       |
| `checks.nix`                            | The smoke, module and assertion checks (flake checks, so CI runs them).       |
| `smoke.nix`, `smoke.sh`                 | The smoke test in the build sandbox.                                          |
| `forwarded-for.nix`, `forwarded-for.sh` | The `X-Forwarded-For` Caddy gives the API, alone and behind a proxy.          |
| `vm.nix`                                | The NixOS VM test. Not a flake check: `nix build -L .#balance-vm-test`.       |

## What you get

| Piece                     | What it is                                                                                                |
| ------------------------- | --------------------------------------------------------------------------------------------------------- |
| `balance-db-owner.service` | One-shot job. Gives the local database to the role `balance-migrate`, and closes it to all other roles.   |
| `balance-migrate.service` | One-shot job. Applies the database migrations. The API and the worker start after it.                     |
| `balance-db-role.service` | One-shot job. Gives the role `balance` its rights: it reads and writes rows, and cannot change a table.    |
| `balance-backup-migrate.service` | Dumps the local database to `/var/backup/balance` when a migration is pending. Runs before `balance-migrate`. |
| `balance-api.service`     | The HTTP API on `127.0.0.1:8787`. It counts as started once `/v1/healthz` answers.                        |
| `balance-worker.service`  | Recurring bills, exchange rates, retention, attachment clean up, demo group resets.                       |
| `services.postgresql`     | A local database `balance`. Peer login over the unix socket, so no password exists.                       |
| `/var/lib/balance/files`  | Attachment files, with the API's `filesystem` driver. The API and the worker share it.                    |
| `services.caddy`          | A virtual host for your domain. It serves the web app and sends `/v1` to the API.                         |
| `balance-admin`           | The operator tool on the system path. It runs as the service user with the service settings.              |

The API, the worker, and `balance-admin` run as the system user `balance`. The migrations and the dump before them run
as `balance-migrate`, which owns the local database and the dumps. So a fault in the API cannot change a table, change
an old event, or read or delete a dump.

With `reverseProxy = "caddy"`, only Caddy, `root`, and `balance` can connect to the API port on the host. Other apps on
the host get a refusal. This needs `networking.firewall.enable`, which is on by default. A monitor on the same host
must use the public address.

The units have a strict sandbox: a read-only system, no capabilities, private
`/tmp`, a system call filter, and no access to home folders. `MemoryDenyWriteExecute` is off on purpose. Node compiles
JavaScript at run time. With that setting on, Node stops at start.

Secrets are files. systemd hands each file to the unit as a credential (`LoadCredential`). A small start script turns
it into the variable the app reads. No secret goes into the Nix store or into a unit file. The files work with
sops-nix and agenix.

The firewall stays closed unless you set `openFirewall = true`.

## Minimal host configuration

The [README](../README.md#balances-nixos-module) of the repository shows the flake input and the import. Then set
this in the configuration of a host:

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

Do not make the `nix-packages` input follow your `nixpkgs`. The checks here use the nixpkgs that this flake pins. A
different nixpkgs gives a different build. No check covers that build, and no binary cache has it.

### Other systems

This flake builds the packages for `x86_64-linux` only. On another system, the module stops with a message. Build the
packages with your own nixpkgs and set both options:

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

Nobody tried such a build. The hash of the pnpm store in `default.nix` can be different on another system. pnpm
fetches the binaries of the build platform.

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
| `demo.enable`                     | `false`                        | A public demo group that anyone can open and change. See "Public demo group".           |
| `limitsFile`                      | the package's `limits.json`    | Rate limits, quotas, caps, retention, demo resets. See "A limits file of your own".     |
| `limits`                          | `{ }`                          | Values over `limitsFile`, by section and key. See "A limits file of your own".          |
| `logLevel`                        | `info`                         | Log level of the API and the worker.                                                    |
| `database.createLocally`          | `true`                         | Local Postgres with peer login.                                                         |
| `database.urlFile`                | none                           | File with a full `DATABASE_URL`, for an existing Postgres.                              |
| `backup.enable`                   | `database.createLocally`       | Dump the local database before each migration. See "Upgrades and rollbacks".            |
| `backup.directory`                | `/var/backup/balance`          | Where those dumps go.                                                                   |
| `backup.keepDays`                 | `14`                           | Days that a dump is kept. Old dumps go with the next dump, so the newest one stays.     |
| `storage.createLocally`           | `true`                         | Files in `/var/lib/balance/files`.                                                      |
| `storage.path`                    | read only                      | Where those files are, for a backup.                                                    |
| `storage.s3.*`                    | none                           | `endpoint`, `bucket`, `region`, `accessKeyFile`, `secretKeyFile` for an S3 store.       |
| `reverseProxy`                    | `caddy`                        | `none` leaves the proxy to you.                                                         |
| `openFirewall`                    | `false`                        | Opens TCP 80 for Caddy, and with `https` TCP 443 and UDP 443.                           |
| `rates.*`                         | as `config/worker.env.example` | `enable`, `providerUrl`, `referenceProvider`, `fallback`, `backfillDays`, `publishUtc`. |
| `scan.provider`                   | `null`                         | `anthropic` or `openai-compatible`, the server reader. Off by default. See "Receipt scan". |
| `scan.anthropic.*`                | none                           | `apiKeyFile`, `model`.                                                                  |
| `scan.openaiCompatible.*`         | none                           | `baseUrl`, `model`, `sentTo`, `apiKeyFile`.                                             |
| `accounts.enable`                 | `false`                        | Passkey accounts. See "Accounts and SSO".                                               |
| `accounts.origin`                 | `baseUrl`                      | `PASSKEY_ORIGIN`. Passkeys are bound to it.                                             |
| `accounts.sso.*`                  | off                            | OpenID Connect sign-in: `issuer`, `clientId`, `clientSecretFile`, `name`, `only`, `allowedGroups`, `sessionDays`. |
| `api.settings`, `worker.settings` | `{}`                           | More environment keys from upstream's example env files. Never secrets.                 |
| `environmentFile`                 | none                           | An extra env file, for settings that must stay out of the store.                        |
| `webRoot`, `caddySite`            | read only                      | The web files and the generated Caddy site, for your own proxy.                         |

A wrong combination stops the build with a clear message. Examples: an external database without
`database.urlFile`, S3 without its key files, the hosted scan without a key file, or a hop count that does not agree
with `trustedProxies`.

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

A proxy in front of Caddy can hold the public name and the certificate. Examples are an edge host, a load balancer,
and a CDN. Caddy then is only the file server on the Balance host. It serves the web app with its headers and sends
`/v1` to the API.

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

| Setting                | Effect                                                                                                                                                              |
| ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `https = false`        | Caddy serves the domain on port 80 and gets no certificate. The proxy in front must serve https.                                                                    |
| `trustedProxies`       | The addresses that the proxy connects from. Caddy keeps `X-Forwarded-For` from them and adds the proxy address. Caddy replaces the header from all other addresses. |
| `trustedProxyHops = 2` | Caddy and one proxy. The API reads the second address from the right, which is the client that the proxy saw. Add 1 for each more proxy.                            |

Without `trustedProxies`, all users have the proxy address and share one rate limit.

The proxy in front must do this:

- Put the client address in `X-Forwarded-For`. Replace the value that the client sent.
- Pass the `Host` header on.
- Do not buffer `/v1/groups/*/stream`. For nginx, the API sends `X-Accel-Buffering: no`.
- Accept a body of 21 MB for the receipt scan.
- Add no headers. Caddy sends all of them.

Open port 80 only to the proxy. A client that connects to Caddy directly gets plain HTTP. All such clients share one
rate limit.

## Your own reverse proxy

Set `reverseProxy = "none"`. Then your proxy must do what upstream's `config/Caddyfile` does:

- Serve `services.balance.webRoot` as the site root. Send unknown paths to `/index.html`.
- Send `/v1/*` to `listen.host:listen.port`. Set `X-Forwarded-For` to the client address and drop the one the client
  sent.
- Never buffer or compress `/v1/groups/*/stream`. It is a Server-Sent Events stream that stays open up to an hour.
- Refuse a `/v1` body over 3 MB, except `POST /v1/groups/<id>/scan`, which may be 21 MB.
- Send the headers of `config/security-headers.caddy` on every answer: the CSP, `Permissions-Policy`,
  `Referrer-Policy: no-referrer`, `X-Content-Type-Options: nosniff`, HSTS, `Cross-Origin-Opener-Policy:
  same-origin`, and `Cross-Origin-Embedder-Policy: require-corp`.
- Cache `/assets/*` and `/ocr/*` for a year (immutable). `/ocr/` holds the on-device receipt reader: the PaddleOCR
  models and the ONNX Runtime files, about 21 MB in versioned folders. Send `no-cache` for `/`,
  `/index.html`, `/sw.js`, and `/manifest.webmanifest`. Send `no-store` for `/g` and `/g/*`.
- Keep `Cross-Origin-Embedder-Policy` on every answer. With it, the receipt reader uses threads.
- Keep no access log with client addresses, or decide that on purpose.

Set `trustedProxyHops` to the number of proxies in front of the API. Another Caddy can `import` the file in
`services.balance.caddySite` inside its own site block.

## Receipt scan

The app has two receipt readers.

- The on-device reader (PaddleOCR) runs in the phone's browser. It needs nothing from the server. Its files are in
  `/ocr/` of the web root, and the module's Caddy site serves them. It is always on.
- The Claude reader runs on the server and calls the hosted Claude API of Anthropic. It is optional and off by
  default. The photos leave your host, so read docs/06-privacy.md of Altirix/balance first. The API then needs
  outbound HTTPS to `api.anthropic.com`.

To turn on the Claude reader, set `scan.provider = "anthropic"` and `scan.anthropic.apiKeyFile`. Keep the key in a
secret file through sops-nix or agenix, as in "Secrets with agenix" above. `scan.anthropic.model` picks the model,
and null keeps the API's default. Other keys of the reader, such as `SCAN_ANTHROPIC_MAX_TOKENS` or
`SCAN_TIMEOUT_SECONDS`, go in `api.settings` (see upstream's `config/api.env.example`).

Upstream adds a new server reader as a code change ("Adding a receipt reader" in upstream's
docs/developer-guide.md). To run such a reader of your own, build the server from your patched source and set it as
`package`. Leave `scan.provider` null, and set `SCAN_PROVIDER` and the reader's other keys in `api.settings`. They
win over the values the module sets. Put its secrets in `environmentFile`, never in `api.settings`.

## Accounts and SSO

Accounts lock a member's payment details. They sign in with passkeys, and with an OpenID Connect provider when
`accounts.sso` is on.

```nix
{
  services.balance.accounts = {
    enable = true;
    sso = {
      enable = true;
      issuer = "https://idm.example.org/oauth2/openid/balance";
      clientSecretFile = "/run/secrets/balance-sso-secret";
      name = "Example SSO";
    };
  };
}
```

1. Register the redirect URI `<accounts.origin>/v1/accounts/sso/callback` at the provider.
2. Give the client the `openid` scope only. Limit who signs in there, or with `allowedGroups`.
3. Leave `clientSecretFile` null for a public client (PKCE only).

Do not change `accounts.origin` later. Every person then signs in again with a recovery code.

## Notifications

Members can turn on notifications for a device. This is on by default. The worker sends them, encrypted, to the push
service of the browser. It needs outbound HTTPS to the hosts in "Notifications" of upstream's deploy/README.md. The
server makes its own keys and keeps them in the database. To turn notifications off, set the same value for both
units:

```nix
{
  services.balance = {
    api.settings.PUSH_ENABLED = "false";
    worker.settings.PUSH_ENABLED = "false";
  };
}
```

## Public demo group

The server can offer one public demo group, so a visitor can try the app before making a group. It is off by
default. To turn it on:

```nix
{
  services.balance.demo.enable = true;
}
```

The module then sets `DEMO_GROUP=on` for the API, the worker, and `balance-admin`. With it off they get
`DEMO_GROUP=off`: no demo route, no entry on the start page, and no demo rows in the database. The demo needs database
migration 0009, which the migration job applies.

| Topic          | Detail                                                                                                            |
| -------------- | ----------------------------------------------------------------------------------------------------------------- |
| Who can use it | Anyone who opens the start page can open the demo group with "Try the demo" and change it.                        |
| Reset          | The worker replaces it with a fresh copy of the sample data on a schedule. Each reset makes a new group and link. |
| Refused        | Photo uploads, the server receipt reader, a PIN, a new link, delete for everyone, imports, payment details.       |
| Quota          | Its own smaller quota. A full demo refuses changes until the next reset. Other groups are not affected.           |
| Group cap      | It does not count against the group cap, and retention never deletes it.                                          |
| Group creation | It works with `groupCreation = "operator"` too.                                                                   |

The reset interval is `resetHours` in the `demo` section of the limits file: 6 hours by default, from 1 to 168. The
module has no option for it. To change it, or the demo quotas `maxEventsPerGroup` and `maxGroupStorageBytes`, use a
limits file of your own (next section). A reset can come up to one worker tick (`worker.tickSeconds`) late.

Anyone can type any text into the demo group. To remove it before the next reset, reset the demo group by hand:

```sh
sudo balance-admin demo reset
```

To turn the demo off, set `demo.enable = false` and switch. The old demo group stays open to the phones that hold its
link until you delete it:

```sh
sudo balance-admin demo remove --yes
```

`DEMO_GROUP` in `api.settings` or `worker.settings` wins over the value of `demo.enable` for that unit, like every key
there. `balance-admin` takes the API's value. Prefer `demo.enable`, which sets the same value for all three.

"Public demo group" in upstream's deploy/README.md has the details: the sample data, what a reset does to a phone that
holds the old group, and what a busy demo can do.

## A limits file of your own

To change a few limits, set them in `limits`, by section and key. The module merges them over `limitsFile` when it
builds (objects merge, other values replace), and the other values stay the package's. This one gives each group 1 GiB
of attachments:

```nix
{
  services.balance.limits.quota.maxAttachmentBytesPerGroup = 1073741824;
}
```

The API stops at start on a key it does not know: take the names from `share/balance/limits.json` of the package.

To replace the whole file, copy `share/balance/limits.json` of the package, edit the copy, and set `limitsFile` to it:

```nix
{
  services.balance.limitsFile = ./balance-limits.json;
}
```

Its `demo` section holds the reset interval and the quotas of the public demo group. The section is optional: a copy
without it gets the defaults. The API checks the file strictly and stops at start on a key it does not know. A copy
made before 2026-12-07 may still hold `gpuSecondsPerIp` of the removed local reader in its `scan` section: remove that
key. Compare your copy with the package's file after each upgrade.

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

`groups create` prints the join link once. The link starts with `baseUrl`. To use a different address, give
`--base-url`. With `groupCreation = "operator"`, this is the only way to make a group.

These commands show and manage the public demo group (see "Public demo group"):

```sh
sudo balance-admin demo status
```

| Command                | Result                                                                                                                 |
| ---------------------- | ---------------------------------------------------------------------------------------------------------------------- |
| `demo status [--json]` | The switch, the reset interval, the current demo group, and when the next reset is due.                                |
| `demo reset`           | Replaces the demo group now. With `demo.enable = false` it exits with code 3.                                          |
| `demo remove [--yes]`  | Deletes the demo group and its link, after you turn the demo off. Without `--yes` it only prints what it would delete. |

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

To restore, put the dump back with the commands in "Upgrades and rollbacks", and the folder with its owner `balance`.

## Upgrades and rollbacks

A new Balance commit comes here first (`default.nix` tells how to bump it). Then update the `nix-packages` input in
the flake of your host and switch:

```sh
nix flake update nix-packages
```

```sh
sudo nixos-rebuild switch --flake .#<host>
```

The migration job runs before the new API starts. Migrations only go forward. An older release may not work on the
newer schema. So the module dumps the local database before a start that has migrations to apply. The dump is in
`/var/backup/balance`. A start without a new migration makes no dump. The very first start dumps the empty database.

If the dump fails, `balance-backup-migrate` fails and the update continues. Thus a full disk does not keep the app off.
Look at the unit after an update. These dumps are on the same host and do not replace the backups above. The newest
one stays until the next migration, also with data that people deleted since.

With an external database, dump it yourself before an update that has new migrations.

To go back to an older release, deploy that release. Then put the dump from before the update back. Changes made after
the dump are lost:

```sh
sudo systemctl stop balance-api balance-worker balance-migrate
sudo -u postgres dropdb balance
sudo -u postgres createdb --owner=balance-migrate balance
sudo cat /var/backup/balance/<file> | sudo -u balance-migrate pg_restore --no-owner --exit-on-error --dbname=balance
sudo systemctl start balance-api balance-worker
```

The start also runs the migrations and gives the new database its owner and rights.

## Checks

```sh
nix build .#balance-server .#balance-web
```

```sh
nix build -L .#checks.x86_64-linux.balance-smoke-open
```

| Check                                                                       | What it does                                                                                                                                                                         |
| --------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `balance-server`, `balance-web`                                             | The packages build.                                                                                                                                                                  |
| `balance-smoke-open`, `balance-smoke-operator`                              | Runs Postgres, the migrations, the API, Caddy, `balance-admin`, and the worker in the build sandbox. One run for each group creation mode, the operator run with the demo group on.  |
| `balance-forwarded-for`                                                     | Reads the `X-Forwarded-For` header that Caddy gives the API, alone and behind a proxy.                                                                                               |
| `balance-module-local`, `balance-module-external`, `balance-module-proxied` | Evaluates three host configurations. Looks for secrets in the unit files. Checks the Caddy config with `caddy adapt`, and `DEMO_GROUP` for the API, the worker, and `balance-admin`. |
| `balance-assertions`                                                        | A wrong combination stops with the message of the module.                                                                                                                            |
| `balance-vm-test` (not a check)                                             | Boots a NixOS VM with the release before this one, updates it, finds the dump, and checks the new release: migrations, the API through Caddy, `balance-admin`, a join, the demo group, the worker, the rights of the database roles, who can reach the API port, a restore.                                                            |

Each check is a CI job. The VM test is not a CI job, because it needs KVM:

```sh
nix build -L .#balance-vm-test
```
