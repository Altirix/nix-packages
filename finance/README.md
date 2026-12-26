# Finance on NixOS

[Finance](https://github.com/Altirix/Finance) shows one person's investments over time. This directory builds its server
and its web app from a pinned commit. It also has a NixOS module, `services.finance`. The flake exports the module as
`nixosModules.finance`.

| File                       | What it is                                                                        |
| -------------------------- | --------------------------------------------------------------------------------- |
| `default.nix`              | The source (commit and hash), the pnpm deps hash, and how to bump them.           |
| `pnpm-deps.nix`            | The pnpm store, one fixed-output fetch shared by the server and the web app.      |
| `server.nix`               | `finance-server`: the API.                                                        |
| `web.nix`                  | `finance-web`: the web app's static files.                                        |
| `license.nix`              | The licence of both packages.                                                     |
| `module.nix`               | The NixOS module.                                                                 |
| `backup.sh`, `restore.sh`  | The dump of the database, and the command that puts one back.                     |
| `checks.nix`               | The module check (a flake check, so CI runs it).                                  |
| `vm.nix`, `vm.py`, `vm-sign-in.py` | The NixOS VM test, with a Kanidm. Not a flake check: `nix build -L .#finance-vm-test`.           |

## What you get

| Piece                            | What it is                                                                                    |
| -------------------------------- | --------------------------------------------------------------------------------------------- |
| `finance-api.service`            | The HTTP API on `127.0.0.1:8788`. It applies the database migrations when it starts.          |
| `finance-backup.timer`           | A dump of the database each night.                                                            |
| `finance-backup-release.service` | A dump before the first start of a new release.                                               |
| `services.postgresql`            | A local database `finance` with a role `finance`. Peer login, so no password exists.          |
| `services.caddy`                 | A virtual host for your domain. It serves the web app and sends `/v1` to the API.             |
| `finance-restore`                | Puts a dump back. Run it as root.                                                             |

The module can share a host with `services.balance`. Both use the same PostgreSQL and the same Caddy. Each app is closed to
the other: no other role can connect to the database `finance`, and only Caddy, `root`, and `finance` can connect to the
API port. The rule for the port needs `networking.firewall.enable`, which is on by default. A monitor on the same host
must use the public address.

Secrets are files. systemd hands each file to the unit as a credential. No secret goes into the Nix store or into a
unit file. The firewall stays closed: open the ports of Caddy yourself.

## Minimal host configuration

```nix
{ inputs, ... }:
{
  imports = [ inputs.nix-packages.nixosModules.finance ];

  services.finance = {
    enable = true;
    domain = "finance.example.org";
    credentialsKeyFile = "/run/secrets/finance-credentials-key";
    sso = {
      issuer = "https://idm.example.org/oauth2/openid/finance";
      clientSecretFile = "/run/secrets/finance-sso-secret";
      allowedGroups = [ "finance_users@idm.example.org" ];
    };
  };
  networking.firewall.allowedTCPPorts = [ 80 443 ];
}
```

Make the key with `openssl rand -base64 32`.

## Sign-in

People sign in with an OpenID Connect provider. There is no other way in: no password and no passkey in the app. When
the provider does not work, nobody can sign in. Open sessions continue.

At the provider, make a confidential client:

| Setting | Value |
| --- | --- |
| Redirect address | `https://<domain>/v1/session/callback` |
| Scopes | `openid`, `groups` |

`sso.allowedGroups` must have a minimum of one group. Write each group as the `groups` claim of the ID token has it.
Kanidm writes `name@domain`. Everybody in these groups sees the same data. The host must reach the provider over https.

This flake builds the packages for `x86_64-linux` only.

## Options

| Option               | Default               | Meaning                                                                                      |
| -------------------- | --------------------- | -------------------------------------------------------------------------------------------- |
| `enable`             | `false`               | Turns Finance on.                                                                            |
| `package`            | `finance-server`      | The server package.                                                                          |
| `webPackage`         | `finance-web`         | The static files of the web app.                                                             |
| `domain`             | none                  | The public host name. People must reach it over https.                                       |
| `https`              | `true`                | Caddy gets a certificate. `false`: plain HTTP on port 80, for a proxy in front.              |
| `trustedProxies`     | `[ ]`                 | Addresses of the proxy in front. The limit on failed sign-ins needs the true client address. |
| `port`               | `8788`                | Port of the API on `127.0.0.1`.                                                              |
| `logLevel`           | `info`                | Log level of the API.                                                                        |
| `sso.issuer`         | none                  | The issuer URL of the provider.                                                              |
| `sso.clientId`       | `finance`             | The client ID at the provider.                                                               |
| `sso.clientSecretFile` | none                | File with the client secret.                                                                 |
| `sso.name`           | `SSO`                 | Name of the provider on the sign-in button.                                                  |
| `sso.allowedGroups`  | none                  | Groups that may sign in.                                                                     |
| `sso.sessionDays`    | `1`                   | Days until Finance asks the provider again.                                                  |
| `credentialsKeyFile` | `null`                | File with the key that encrypts the provider keys. `null`: no provider can be connected.     |
| `eodhdKeyFile`       | `null`                | File with the EODHD key. `null`: no daily prices for accounts kept from files, and no benchmark. |
| `backup.enable`      | `true`                | Dumps each night and before a new release.                                                   |
| `backup.directory`   | `/var/backup/finance` | Where the dumps go.                                                                          |
| `backup.keepDays`    | `14`                  | Days that a dump is kept.                                                                    |
| `backup.schedule`    | `*-*-* 01:30:00`      | Time of the nightly dump (systemd `OnCalendar`).                                             |

With a proxy in front that serves https, set `https = false` and put its address in `trustedProxies`. The proxy must set
`X-Forwarded-For` and pass `Host`.

## Backup and restore

The dumps are on the same host as the database. Copy `backup.directory` to a different host too.

Keep a copy of the credentials key away from the dumps. A dump has the provider keys in encrypted form. Without the
key, you must type the provider keys again.

Make a dump now:

```sh
sudo systemctl start finance-backup
```

Put a dump back:

```sh
sudo ls /var/backup/finance
sudo finance-restore /var/backup/finance/<file>
```

The command first reads the dump into a new database. A dump that it cannot read changes nothing. It keeps the database
that it replaces as `finance_replaced`, until the next restore.

A new release can change the database, and an older release cannot use the changed one. To go back to an older release,
deploy that release, then put back the dump from before the update.
