# services.finance: Finance on NixOS. The API as a systemd unit, Postgres on the same host, Caddy in front, a nightly dump
# of the database, and `finance-restore` on the system path. People sign in with an OpenID Connect provider. Exported by flake.nix as
# nixosModules.finance; `self` gives the default packages. It can share a host with services.balance. See README.md.
{ self }:
{ config, lib, pkgs, ... }:
let
  inherit (lib) mkEnableOption mkIf mkMerge mkOption types;

  cfg = config.services.finance;
  own = self.packages.${pkgs.stdenv.hostPlatform.system};
  # The system user, its Postgres role (peer authentication over the unix socket, so no password exists) and database.
  name = "finance";
  databaseUrl = "postgresql://${name}@localhost/${name}?host=/run/postgresql";
  api = "127.0.0.1:${toString cfg.port}";

  # Secrets are files. systemd hands each to the unit as a credential and this script exports it, so none is in the Nix
  # store or in the unit.
  credentials = lib.filterAttrs (_: file: file != null) {
    CREDENTIALS_KEY = cfg.credentialsKeyFile;
    EODHD_API_KEY = cfg.eodhdKeyFile;
    SSO_CLIENT_SECRET = cfg.sso.clientSecretFile;
  };
  startApi = pkgs.writeShellScript "finance-api-start" ''
    set -eu
    ${lib.concatMapStrings (var: ''
      ${var}="$(cat "$CREDENTIALS_DIRECTORY/${var}")"
      export ${var}
    '') (lib.attrNames credentials)}
    exec ${lib.getExe' cfg.package "finance-api"}
  '';

  # As balance/module.nix: MemoryDenyWriteExecute stays off, Node compiles JavaScript at run time.
  hardening = {
    User = name;
    Group = name;
    UMask = "0077";
    NoNewPrivileges = true;
    PrivateTmp = true;
    PrivateDevices = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    ProtectControlGroups = true;
    ProtectClock = true;
    ProtectHostname = true;
    ProtectProc = "invisible";
    ProcSubset = "pid";
    RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" ];
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    RemoveIPC = true;
    LockPersonality = true;
    SystemCallArchitectures = "native";
    SystemCallFilter = [ "@system-service" "~@privileged" ];
    SystemCallErrorNumber = "EPERM";
    CapabilityBoundingSet = "";
    DevicePolicy = "closed";
  };

  postgresql = config.services.postgresql.package;
  backupEnv = {
    DATABASE = name;
    DATABASE_USER = name;
    BACKUP_DIR = cfg.backup.directory;
    KEEP_DAYS = toString cfg.backup.keepDays;
    RELEASE = "${cfg.package}";
  };
  backup = pkgs.writeShellApplication {
    name = "finance-backup";
    runtimeInputs = [ pkgs.coreutils pkgs.findutils postgresql ];
    text = builtins.readFile ./backup.sh;
  };
  backupUnit = args: {
    after = [ "postgresql.target" ];
    requires = [ "postgresql.target" ];
    environment = backupEnv;
    serviceConfig = hardening // {
      Type = "oneshot";
      ExecStart = "${lib.getExe backup} ${args}";
      RestrictAddressFamilies = [ "AF_UNIX" ];
      ReadWritePaths = [ cfg.backup.directory ];
    };
  };
  restore = pkgs.writeShellApplication {
    name = "finance-restore";
    runtimeInputs = [ pkgs.coreutils pkgs.util-linux config.systemd.package postgresql ];
    runtimeEnv = backupEnv;
    text = builtins.readFile ./restore.sh;
  };

in
{
  options.services.finance = {
    enable = mkEnableOption "Finance, one person's investments over time";

    package = mkOption {
      type = types.package;
      default = own.finance-server;
      defaultText = lib.literalExpression "nix-packages.packages.\${system}.finance-server";
      description = "The server package.";
    };
    webPackage = mkOption {
      type = types.package;
      default = own.finance-web;
      defaultText = lib.literalExpression "nix-packages.packages.\${system}.finance-web";
      description = "The web app's static files.";
    };

    domain = mkOption {
      type = types.str;
      example = "finance.example.org";
      description = "The public host name. Caddy serves it. People must reach it over https.";
    };
    https = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Caddy gets a certificate for `domain`. False: plain HTTP on port 80, for a proxy in front that serves https.
        List that proxy in `trustedProxies`.
      '';
    };
    trustedProxies = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "192.0.2.1" ];
      description = ''
        Addresses of the proxy in front of Caddy, one hop. Only its X-Forwarded-For counts, which the limit on failed
        sign-ins goes by.
      '';
    };
    port = mkOption {
      type = types.port;
      default = 8788;
      description = "Port the API listens on, on 127.0.0.1.";
    };
    logLevel = mkOption {
      type = types.enum [ "debug" "info" "warn" "error" "silent" ];
      default = "info";
      description = "Log level of the API.";
    };

    # The only way in. Register https://<domain>/v1/session/callback at the provider.
    sso = {
      issuer = mkOption {
        type = types.str;
        example = "https://idm.example.org/oauth2/openid/finance";
        description = "The issuer URL. The API reads <issuer>/.well-known/openid-configuration, over https.";
      };
      clientId = mkOption {
        type = types.str;
        default = "finance";
        description = "The client ID at the provider.";
      };
      clientSecretFile = mkOption {
        type = types.path;
        example = "/run/secrets/finance-sso-secret";
        description = "A file with the client secret.";
      };
      name = mkOption {
        type = types.str;
        default = "SSO";
        example = "Kanidm";
        description = "The name of the provider on the sign-in button.";
      };
      allowedGroups = mkOption {
        type = types.nonEmptyListOf types.str;
        example = [ "finance_users@idm.example.org" ];
        description = ''
          Groups that may sign in, as the ID token's `groups` claim has them. Everybody in them sees the same data.
        '';
      };
      sessionDays = mkOption {
        type = types.ints.positive;
        default = 1;
        description = "Days until Finance asks the provider again. It does not hear when the session there ends.";
      };
    };

    credentialsKeyFile = mkOption {
      type = types.nullOr types.path;
      default = null;
      example = "/run/secrets/finance-credentials-key";
      description = ''
        A file with the key that encrypts the provider keys: `openssl rand -base64 32`. null: no provider can be
        connected. Keep a copy away from the database backups. Without it the provider keys have to be entered again.
      '';
    };
    eodhdKeyFile = mkOption {
      type = types.nullOr types.path;
      default = null;
      example = "/run/secrets/finance-eodhd-key";
      description = "A file with the EODHD key, for the benchmark and daily prices of accounts kept from files. null: neither.";
    };

    backup = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Dump the database every night, and before the first start of a new release. The dumps are on this host only:
          copy `backup.directory` to another one too.
        '';
      };
      directory = mkOption {
        type = types.path;
        default = "/var/backup/finance";
        description = "Where the dumps go. Only the service user and root can read it.";
      };
      keepDays = mkOption {
        type = types.ints.positive;
        default = 14;
        description = "Days a dump is kept.";
      };
      schedule = mkOption {
        type = types.str;
        default = "*-*-* 01:30:00";
        description = "When the nightly dump is made (systemd OnCalendar).";
      };
    };
  };

  config = mkIf cfg.enable (mkMerge [
    {
      users.users.${name} = {
        isSystemUser = true;
        group = name;
      };
      users.groups.${name} = { };

      services.postgresql = {
        enable = true;
        ensureDatabases = [ name ];
        ensureUsers = [
          {
            inherit name;
            ensureDBOwnership = true;
          }
        ];
      };

      systemd.services.finance-api = {
        description = "Finance API";
        wantedBy = [ "multi-user.target" ];
        after = [ "network-online.target" "postgresql.target" ];
        wants = [ "network-online.target" ];
        requires = [ "postgresql.target" ];
        environment = {
          NODE_ENV = "production";
          DATABASE_URL = databaseUrl;
          PUBLIC_ORIGIN = "https://${cfg.domain}";
          API_HOST = "127.0.0.1";
          API_PORT = toString cfg.port;
          # Caddy, and the proxy in front of it.
          TRUSTED_PROXY_HOPS = if cfg.trustedProxies == [ ] then "1" else "2";
          LOG_LEVEL = cfg.logLevel;
          SSO_ISSUER = cfg.sso.issuer;
          SSO_CLIENT_ID = cfg.sso.clientId;
          SSO_NAME = cfg.sso.name;
          SSO_ALLOWED_GROUPS = lib.concatStringsSep "," cfg.sso.allowedGroups;
          SSO_SESSION_DAYS = toString cfg.sso.sessionDays;
        };
        path = [ pkgs.curl ];
        serviceConfig = hardening // {
          # Postgres lets every role connect to every database: the other apps of the host lose that here. Also after
          # finance-restore, which makes a new database.
          ExecStartPre = "${lib.getExe' postgresql "psql"} -X -q -h /run/postgresql -d ${name} -c 'REVOKE CONNECT, TEMPORARY ON DATABASE ${name} FROM PUBLIC'";
          ExecStart = startApi;
          # It migrates the database first, so it counts as started once it answers.
          ExecStartPost = pkgs.writeShellScript "finance-api-ready" ''
            for _ in $(seq 1 90); do
              if curl -fsS -o /dev/null http://${api}/v1/healthz 2>/dev/null; then exit 0; fi
              sleep 1
            done
            echo "the API did not answer /v1/healthz within 90 s" >&2
            exit 1
          '';
          LoadCredential = lib.mapAttrsToList (var: file: "${var}:${file}") credentials;
          TimeoutStartSec = 120;
          TimeoutStopSec = 20;
          Restart = "on-failure";
          RestartSec = 5;
        };
      };

      # Only Caddy may open connections to the API. The unit itself asks its health route at the start.
      networking = import ../loopback-guard.nix { inherit config lib; } {
        name = "finance-api";
        inherit (cfg) port;
        users = [ "root" config.services.caddy.user name ];
      };

      services.caddy = {
        enable = true;
        virtualHosts.${if cfg.https then cfg.domain else "http://${cfg.domain}"} = {
          # The imported rules discard the access log.
          logFormat = null;
          extraConfig = ''
            import ${cfg.package}/share/finance/finance.caddy ${api} ${cfg.webPackage} {
              proxy {
                ${lib.optionalString (cfg.trustedProxies != [ ])
                  "trusted_proxies ${lib.concatStringsSep " " cfg.trustedProxies}"}
              }
            }
          '';
        };
      };
    }

    (mkIf cfg.backup.enable {
      environment.systemPackages = [ restore ];
      systemd.tmpfiles.settings.finance.${cfg.backup.directory}.d = {
        user = name;
        group = name;
        mode = "0700";
      };

      systemd.services.finance-backup = backupUnit "" // { description = "Dump of the Finance database"; };
      systemd.timers.finance-backup = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = cfg.backup.schedule;
          # A night missed while the host was off is made up at boot.
          Persistent = true;
        };
      };

      # A new release may migrate the database, which only goes forward. `wants`: a full disk does not keep the app off.
      systemd.services.finance-backup-release = backupUnit "--new-release" // {
        description = "Dump of the Finance database before a new release";
      };
      systemd.services.finance-api = {
        wants = [ "finance-backup-release.service" ];
        after = [ "finance-backup-release.service" ];
      };
    })
  ]);
}
