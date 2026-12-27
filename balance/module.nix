# services.balance: the balance server on NixOS. The API, the worker and a migration job as systemd units, Postgres
# and file storage on the same host by default, Caddy in front, and `balance-admin` on the system path. Exported by
# flake.nix as nixosModules.balance; `self` gives the default packages, this flake's builds. See README.md.
{ self }:
{ config, lib, pkgs, ... }:
let
  inherit (lib)
    mkEnableOption
    mkOption
    mkIf
    mkMerge
    types
    literalExpression
    optional
    optionalAttrs
    ;

  cfg = config.services.balance;
  system = pkgs.stdenv.hostPlatform.system;
  # This flake's builds, where it has them for the host's system.
  ownPackage =
    name:
    self.packages.${system}.${name} or (throw ''
      services.balance: Altirix/nix-packages builds ${name} for ${lib.concatStringsSep ", " (lib.attrNames self.packages)} only, not for ${system}. Set services.balance.package and services.balance.webPackage to builds of your own (balance/README.md, "Other systems").
    '');

  # The limits file the API and the worker read: limitsFile, with `limits` merged over it (jq's `*`, recursive) when
  # that is not empty.
  limitsFile =
    if cfg.limits == { } then
      cfg.limitsFile
    else
      pkgs.runCommand "balance-limits.json"
        {
          nativeBuildInputs = [ pkgs.jq ];
          overrides = builtins.toJSON cfg.limits;
          passAsFile = [ "overrides" ];
        }
        ''
          jq --slurpfile over "$overridesPath" '. * $over[0]' ${cfg.limitsFile} > $out
        '';

  stateDir = "/var/lib/balance";
  filesDir = "${stateDir}/files";

  databaseUrlOf = user: "postgresql://${user}@localhost/${cfg.database.name}?host=/run/postgresql";
  databaseUrl = databaseUrlOf cfg.user;

  # Who owns a local database, its tables and the dumps: a system user and Postgres role of its own, which only the
  # migration job and the dump before it run as. The API, the worker and balance-admin run as `user`, whose role reads
  # and writes rows and cannot change a table (upstream's deploy/postgres/app-role.sql).
  dbOwner = "${cfg.user}-migrate";
  asDbOwner = optionalAttrs cfg.database.createLocally {
    User = dbOwner;
    Group = dbOwner;
  };

  # Secrets are files. systemd hands each to the unit as a credential (LoadCredential, readable only by the unit), and
  # envExec exports it under the name the app reads. Nothing secret is in the Nix store or in the unit's environment
  # block. name of the credential -> { var, file }.
  credentials = lib.filterAttrs (_: c: c.file != null) {
    database-url = {
      var = "DATABASE_URL";
      file = if cfg.database.createLocally then null else cfg.database.urlFile;
    };
    s3-access-key = {
      var = "OBJECT_STORAGE_ACCESS_KEY";
      file = if cfg.storage.createLocally then null else cfg.storage.s3.accessKeyFile;
    };
    s3-secret-key = {
      var = "OBJECT_STORAGE_SECRET_KEY";
      file = if cfg.storage.createLocally then null else cfg.storage.s3.secretKeyFile;
    };
    anthropic-api-key = {
      var = "ANTHROPIC_API_KEY";
      file = if cfg.scan.provider == "anthropic" then cfg.scan.anthropic.apiKeyFile else null;
    };
    openai-api-key = {
      var = "SCAN_OPENAI_API_KEY";
      file = if cfg.scan.provider == "openai-compatible" then cfg.scan.openaiCompatible.apiKeyFile else null;
    };
    sso-client-secret = {
      var = "SSO_CLIENT_SECRET";
      file = if cfg.accounts.sso.enable then cfg.accounts.sso.clientSecretFile else null;
    };
  };
  loadCredential = lib.mapAttrsToList (name: c: "${name}:${c.file}") credentials;

  envExec = pkgs.writeShellScript "balance-env-exec" ''
    set -eu
    # Not cat: the transient unit of balance-admin has no coreutils in its PATH.
    ${lib.concatStrings (
      lib.mapAttrsToList (name: c: ''
        if [ -n "''${CREDENTIALS_DIRECTORY:-}" ] && [ -r "$CREDENTIALS_DIRECTORY/${name}" ]; then
          ${c.var}="$(<"$CREDENTIALS_DIRECTORY/${name}")"
          export ${c.var}
        fi
      '') credentials
    )}
    exec "$@"
  '';

  storageEnv =
    if cfg.storage.createLocally then
      {
        OBJECT_STORAGE_DRIVER = "filesystem";
        OBJECT_STORAGE_PATH = filesDir;
      }
    else
      {
        OBJECT_STORAGE_DRIVER = "s3";
        OBJECT_STORAGE_ENDPOINT = cfg.storage.s3.endpoint;
        OBJECT_STORAGE_BUCKET = cfg.storage.s3.bucket;
        OBJECT_STORAGE_REGION = cfg.storage.s3.region;
      };

  commonEnv = {
    NODE_ENV = "production";
    LOG_LEVEL = cfg.logLevel;
    LIMITS_FILE = toString limitsFile;
    # The API, the worker and balance-admin read the same switch.
    DEMO_GROUP = if cfg.demo.enable then "on" else "off";
  }
  // optionalAttrs cfg.database.createLocally { DATABASE_URL = databaseUrl; }
  // storageEnv;

  # The environment of each server reader the module knows, by its SCAN_PROVIDER id. A new reader adds an entry here
  # and its id to the enum of `scan.provider`.
  scanProviderEnv = {
    anthropic = optionalAttrs (cfg.scan.anthropic.model != null) {
      SCAN_ANTHROPIC_MODEL = cfg.scan.anthropic.model;
    };
    openai-compatible = {
      SCAN_OPENAI_BASE_URL = cfg.scan.openaiCompatible.baseUrl;
      SCAN_OPENAI_MODEL = cfg.scan.openaiCompatible.model;
      SCAN_OPENAI_SENT_TO = cfg.scan.openaiCompatible.sentTo;
    };
  };

  sso = cfg.accounts.sso;
  accountsEnv = optionalAttrs cfg.accounts.enable { PASSKEY_ORIGIN = cfg.accounts.origin; }
    // optionalAttrs sso.enable (
      {
        SSO_ISSUER = sso.issuer;
        SSO_CLIENT_ID = sso.clientId;
        SSO_NAME = sso.name;
        SSO_ONLY = lib.boolToString sso.only;
        SSO_SESSION_DAYS = toString sso.sessionDays;
      }
      // optionalAttrs (sso.allowedGroups != [ ]) { SSO_ALLOWED_GROUPS = lib.concatStringsSep "," sso.allowedGroups; }
    );

  scanEnv = optionalAttrs (cfg.scan.provider != null) (
    { SCAN_PROVIDER = cfg.scan.provider; } // scanProviderEnv.${cfg.scan.provider}
  );

  apiEnv =
    commonEnv
    // {
      API_ENV = "production";
      # What GET /v1/healthz answers.
      APP_VERSION = cfg.package.version or "0.0.0";
      API_HOST = cfg.listen.host;
      API_PORT = toString cfg.listen.port;
      TRUSTED_PROXY_HOPS = toString cfg.trustedProxyHops;
      GROUP_CREATION = cfg.groupCreation;
    }
    // scanEnv
    // accountsEnv
    // cfg.api.settings;

  workerEnv =
    commonEnv
    // {
      WORKER_ENV = "production";
      WORKER_TICK_SECONDS = toString cfg.worker.tickSeconds;
      WORKER_HEALTH_FILE = "/run/balance-worker/alive";
      RATES_ENABLED = lib.boolToString cfg.rates.enable;
      RATES_PROVIDER_URL = cfg.rates.providerUrl;
      RATES_REFERENCE_PROVIDER = cfg.rates.referenceProvider;
      RATES_FALLBACK = cfg.rates.fallback;
      RATES_BACKFILL_DAYS = toString cfg.rates.backfillDays;
      RATES_PUBLISH_UTC = cfg.rates.publishUtc;
    }
    // cfg.worker.settings;

  # The admin tool reads what the API reads, and the site address for the join links it prints.
  adminEnv = apiEnv // { PUBLIC_BASE_URL = cfg.baseUrl; };

  # A strict sandbox for the Node processes. MemoryDenyWriteExecute stays off: V8 compiles JavaScript to machine code
  # at run time, and Node stops at start with it on (tested with the kernel's PR_SET_MDWE, which systemd uses).
  hardening = {
    User = cfg.user;
    Group = cfg.group;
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
    RestrictAddressFamilies = [
      "AF_UNIX"
      "AF_INET"
      "AF_INET6"
    ];
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    RemoveIPC = true;
    LockPersonality = true;
    MemoryDenyWriteExecute = false;
    SystemCallArchitectures = "native";
    SystemCallFilter = [
      "@system-service"
      "~@privileged"
    ];
    SystemCallErrorNumber = "EPERM";
    CapabilityBoundingSet = "";
    AmbientCapabilities = "";
    DevicePolicy = "closed";
    LoadCredential = loadCredential;
  }
  // optionalAttrs (cfg.environmentFile != null) { EnvironmentFile = cfg.environmentFile; };

  # host:port as a URL wants it (an IPv6 address in brackets).
  apiAddress =
    let
      h = cfg.listen.host;
    in
    "${if lib.hasInfix ":" h then "[${h}]" else h}:${toString cfg.listen.port}";

  # The target, not the service: the roles and the database exist only then.
  dbUnits = optional cfg.database.createLocally "postgresql.target";
  # After the migrations, the role of the API and the worker gets its rights.
  readyUnits = [ "balance-migrate.service" ] ++ optional cfg.database.createLocally "balance-db-role.service";

  # A run of SQL as the Postgres superuser, on the variables that app-role.sql reads too. Peer login: no password.
  dbUnit = sql: {
    environment = {
      POSTGRES_DB = cfg.database.name;
      POSTGRES_USER = dbOwner;
      APP_DB_USER = cfg.user;
      APP_DB_PASSWORD = "";
    };
    serviceConfig = removeAttrs hardening [ "LoadCredential" "EnvironmentFile" ] // {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "postgres";
      Group = "postgres";
      RestrictAddressFamilies = [ "AF_UNIX" ];
      ExecStart = "${lib.getExe' config.services.postgresql.package "psql"} -X -q -v ON_ERROR_STOP=1 --single-transaction -d ${cfg.database.name} -f ${pkgs.writeText "balance-db.sql" ''
        ${lib.concatMapStringsSep "\n" (v: "\\getenv ${v} ${v}") [ "POSTGRES_DB" "POSTGRES_USER" "APP_DB_USER" ]}
        ${sql}
      ''}";
    };
  };

  # Only Caddy may open connections to the API. The unit itself asks its health route at the start.
  guard = import ../loopback-guard.nix { inherit config lib; } {
    name = "balance-api";
    inherit (cfg.listen) port;
    users = [ "root" config.services.caddy.user cfg.user ];
  };

  backup = pkgs.writeShellApplication {
    name = "balance-backup";
    runtimeInputs = [ pkgs.coreutils pkgs.findutils config.services.postgresql.package cfg.package ];
    text = builtins.readFile ./backup.sh;
  };

  balanceAdmin = pkgs.writeShellScriptBin "balance-admin" ''
    # Runs the operator tool as the service user, with the API's settings and credentials, in a transient unit.
    if [ "$(id -u)" != 0 ]; then
      echo "balance-admin: run it as root (sudo balance-admin ...): it starts a unit as ${cfg.user}" >&2
      exit 1
    fi
    # `groups create` needs the site's address for the join link it prints: baseUrl, unless the caller gives one.
    if [ "''${1:-}" = groups ] && [ "''${2:-}" = create ]; then
      given=
      for arg in "$@"; do
        case "$arg" in
          --base-url | --base-url=*) given=1 ;;
        esac
      done
      if [ -z "$given" ]; then
        set -- "$@" --base-url ${lib.escapeShellArg cfg.baseUrl}
      fi
    fi
    exec ${config.systemd.package}/bin/systemd-run --quiet --pipe --wait --collect --service-type=exec \
      --unit="balance-admin-$$" \
      ${
        lib.concatMapStringsSep " " (p: "--property=${lib.escapeShellArg p}") (
          [
            "User=${cfg.user}"
            "Group=${cfg.group}"
            "NoNewPrivileges=yes"
            "PrivateTmp=yes"
            "ProtectSystem=strict"
            "ProtectHome=yes"
            "UMask=0077"
            "StateDirectory=balance"
          ]
          ++ map (c: "LoadCredential=${c}") loadCredential
          ++ optional (cfg.environmentFile != null) "EnvironmentFile=${cfg.environmentFile}"
          ++ optional cfg.database.createLocally "After=postgresql.target"
        )
      } \
      ${lib.concatStringsSep " " (lib.mapAttrsToList (k: v: lib.escapeShellArg "--setenv=${k}=${v}") adminEnv)} \
      ${envExec} ${lib.getExe' cfg.package "balance-admin"} "$@"
  '';

  site = pkgs.callPackage ./caddy.nix { } {
    configDir = "${cfg.package}/share/balance";
    upstream = apiAddress;
    webRoot = cfg.webPackage;
    behindProxy = cfg.trustedProxies != [ ];
  };

  # Caddy's address for the site. A bare name gets a certificate and https, http:// is plain HTTP on port 80.
  siteAddress = if cfg.https then cfg.domain else "http://${cfg.domain}";
in
{
  options.services.balance = {
    enable = mkEnableOption "Balance, a self-hosted bill splitting server";

    package = mkOption {
      type = types.package;
      default = ownPackage "balance-server";
      defaultText = literalExpression "nix-packages.packages.\${system}.balance-server";
      description = ''
        The server package: the API, the worker, the migration job and balance-admin. The default is the build of
        Altirix/nix-packages, with the nixpkgs that flake pins.
      '';
    };

    webPackage = mkOption {
      type = types.package;
      default = ownPackage "balance-web";
      defaultText = literalExpression "nix-packages.packages.\${system}.balance-web";
      description = "The web app's static files.";
    };

    domain = mkOption {
      type = types.str;
      example = "balance.example.org";
      description = ''
        The public host name. Caddy serves it and, with `https`, gets its certificate. It also gives the default of
        `baseUrl`.
      '';
    };

    baseUrl = mkOption {
      type = types.str;
      default = "https://${cfg.domain}";
      defaultText = literalExpression ''"https://''${config.services.balance.domain}"'';
      description = ''
        The public address of the site, with no path. `balance-admin groups create` puts it in the join link it
        prints, unless it is called with a `--base-url` of its own.
      '';
    };

    user = mkOption {
      type = types.str;
      default = "balance";
      description = ''
        The system user of the API and the worker, and of the migration job with an external database. With a local
        database it is also their Postgres role (peer authentication over the unix socket). The local database belongs
        to a second user and role, `<user>-migrate`, which runs the migrations.
      '';
    };

    group = mkOption {
      type = types.str;
      default = "balance";
      description = "The group of `user`.";
    };

    listen = {
      host = mkOption {
        type = types.str;
        default = "127.0.0.1";
        description = ''
          Address the API listens on. Keep a loopback address behind a proxy on the same host. The API takes no
          unix socket.
        '';
      };
      port = mkOption {
        type = types.port;
        default = 8787;
        description = "Port the API listens on.";
      };
    };

    trustedProxyHops = mkOption {
      type = types.ints.between 0 5;
      default = 1;
      description = ''
        Proxies between the internet and the API (TRUSTED_PROXY_HOPS, see "The client IP and the proxy" in
        deploy/README.md of Altirix/balance). 1 for Caddy alone. Add one for each CDN or proxy in front of it, and
        list those in `trustedProxies`.
      '';
    };

    trustedProxies = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "192.0.2.1" ];
      description = ''
        Addresses or CIDR ranges of the proxies in front of Caddy: an edge host, a load balancer, a CDN. Caddy keeps
        the X-Forwarded-For they send and adds their address to it, so the API still finds each client's address
        (`trustedProxyHops`, 2 for one proxy in front). From every other address Caddy replaces the header, as it
        does when this is empty. Only with `reverseProxy = "caddy"`. It becomes `trusted_proxies` in the `servers`
        block of Caddy's global options, so it holds for every site of this Caddy.
      '';
    };

    https = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Caddy gets a certificate for `domain` and serves https. False: Caddy serves `domain` over plain HTTP on port
        80 and asks for no certificate, for a proxy in front that holds the certificate and the public name (list
        it in `trustedProxies`). The app only works over https in the browser, so that proxy must serve it. Only
        with `reverseProxy = "caddy"`.
      '';
    };

    logLevel = mkOption {
      type = types.enum [
        "debug"
        "info"
        "warn"
        "error"
        "silent"
      ];
      default = "info";
      description = "Log level of the API and the worker.";
    };

    groupCreation = mkOption {
      type = types.enum [
        "open"
        "operator"
      ];
      default = "open";
      description = ''
        Who may create a group. `open`: anyone who reaches the site. `operator`: only the operator, with
        `balance-admin groups create` on the host.
      '';
    };

    demo.enable = mkOption {
      type = types.bool;
      default = false;
      description = ''
        A public demo group (DEMO_GROUP=on for the API, the worker and balance-admin), so a visitor can try the app
        before making a group. The start page shows "Try the demo". Anyone who opens the start page can open the
        demo group and change it. The worker replaces it with fresh sample data every `demo.resetHours` hours of
        the limits file (6 by default, see `limitsFile`); `balance-admin demo reset` replaces it at once. The demo
        group takes no photo uploads, no server receipt scan, no PIN, no new link, no imports and no payment
        details, has its own smaller quota, and does not count against the group cap. It works with
        `groupCreation = "operator"`. False: no demo route and no entry on the start page. After turning it off,
        run `balance-admin demo remove --yes` to delete the old demo group. See "Public demo group" in
        deploy/README.md of Altirix/balance.
      '';
    };

    limitsFile = mkOption {
      type = types.path;
      default = "${cfg.package}/share/balance/limits.json";
      defaultText = literalExpression ''"''${config.services.balance.package}/share/balance/limits.json"'';
      description = ''
        Rate limits, quotas, instance caps, retention, and the reset interval and quotas of the demo group (its
        `demo` section) (config/limits.json of Altirix/balance). Read at start. To change a few values, use
        `limits`. To replace the whole file, copy the file of the package, edit it and point this option at the copy.
      '';
    };

    limits = mkOption {
      inherit (pkgs.formats.json { }) type;
      default = { };
      example = literalExpression "{ quota.maxAttachmentBytesPerGroup = 1073741824; }";
      description = ''
        Values over `limitsFile`, by section and key, merged into it at build time (jq's `*`: objects merge, every
        other value replaces). Keys not named keep the file's values. The API stops at start on a key it does not
        know, so check names against the package's limits.json.
      '';
    };

    environmentFile = mkOption {
      type = types.nullOr types.path;
      default = null;
      example = "/run/secrets/balance.env";
      description = ''
        An extra environment file (KEY=value lines) for the API, the worker, the migration job and balance-admin.
        For settings that must not be in the Nix store, as a sops-nix or agenix template. It is read by systemd as
        root, so it may be readable by root only.
      '';
    };

    api.settings = mkOption {
      type = types.attrsOf types.str;
      default = { };
      example = {
        API_MAX_BODY_BYTES = "1048576";
      };
      description = ''
        More environment for the API and balance-admin (keys of config/api.env.example of Altirix/balance). They win
        over the values the module sets. Never put a secret here: it ends up in the Nix store.
      '';
    };

    worker = {
      tickSeconds = mkOption {
        type = types.ints.between 10 86400;
        default = 900;
        description = "Pause between two worker ticks, in seconds.";
      };
      settings = mkOption {
        type = types.attrsOf types.str;
        default = { };
        example = {
          ATTACHMENT_GC_GRACE_SECONDS = "172800";
        };
        description = ''
          More environment for the worker (keys of config/worker.env.example of Altirix/balance). Never put a secret
          here.
        '';
      };
    };

    database = {
      createLocally = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Use services.postgresql on this host: a database and a role named after `database.name` and `user`, reached
          over the unix socket with peer authentication. No password exists. When false, set `database.urlFile`.
        '';
      };
      name = mkOption {
        type = types.str;
        default = "balance";
        description = "Name of the local database.";
      };
      urlFile = mkOption {
        type = types.nullOr types.path;
        default = null;
        example = "/run/secrets/balance-database-url";
        description = ''
          A file holding the full DATABASE_URL of an existing Postgres, password included, for example
          `postgres://balance:secret@db.lan:5432/balance`. Only used when `database.createLocally` is false.
        '';
      };
    };

    backup = {
      enable = mkOption {
        type = types.bool;
        default = cfg.database.createLocally;
        defaultText = literalExpression "config.services.balance.database.createLocally";
        description = ''
          Dump the local database before a start that migrates it. The dumps are on this host only, and they are not a
          nightly backup.
        '';
      };
      directory = mkOption {
        type = types.path;
        default = "/var/backup/balance";
        description = "Where the dumps go. Only the service user and root can read it.";
      };
      keepDays = mkOption {
        type = types.ints.positive;
        default = 14;
        description = "Days a dump is kept. Old ones go with the next dump, so the newest one always stays.";
      };
    };

    storage = {
      path = mkOption {
        type = types.path;
        readOnly = true;
        default = filesDir;
        description = "Where the attachment files are with `storage.createLocally`, for a backup of your own.";
      };
      createLocally = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Keep attachment files on this host, in ${filesDir}, with the API's filesystem driver. The API and the
          worker run as the same user and share the folder. No object store runs. When false, set the `storage.s3`
          options for an S3 compatible store (Garage, SeaweedFS, MinIO, a cloud bucket).
        '';
      };
      s3 = {
        endpoint = mkOption {
          type = types.nullOr types.str;
          default = null;
          example = "http://127.0.0.1:3900";
          description = "Base URL of the S3 compatible store.";
        };
        bucket = mkOption {
          type = types.str;
          default = "balance-attachments";
          description = "The bucket. The API makes it at start when the key may do so.";
        };
        region = mkOption {
          type = types.str;
          default = "us-east-1";
          description = "The region the store expects in signatures.";
        };
        accessKeyFile = mkOption {
          type = types.nullOr types.path;
          default = null;
          description = "A file holding the access key of a user that may use only this bucket.";
        };
        secretKeyFile = mkOption {
          type = types.nullOr types.path;
          default = null;
          description = "A file holding the secret key of that user.";
        };
      };
    };

    reverseProxy = mkOption {
      type = types.enum [
        "caddy"
        "none"
      ];
      default = "caddy";
      description = ''
        `caddy`: a services.caddy virtual host for `domain` that serves the web app and sends /v1 to the API, with
        the headers, CSP, body limits, stream flush and cache rules of config/Caddyfile. `none`: nothing is set up;
        point your own proxy at `listen` and at the web root (balance/README.md of Altirix/nix-packages says what it
        must do).
      '';
    };

    openFirewall = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Open Caddy's ports: TCP 80, and with `https` TCP 443 and UDP 443. Only with `reverseProxy = "caddy"`.
      '';
    };

    webRoot = mkOption {
      type = types.path;
      readOnly = true;
      default = cfg.webPackage;
      defaultText = literalExpression "config.services.balance.webPackage";
      description = "The static files to serve, for a proxy of your own.";
    };

    caddySite = mkOption {
      type = types.path;
      readOnly = true;
      default = site;
      defaultText = literalExpression "<generated from config/Caddyfile>";
      description = ''
        The Caddy site body the module serves (for `reverseProxy = "caddy"`), also useful as a reference for another
        proxy: `import` it inside a site block of your own Caddy.
      '';
    };

    rates = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Fetch public daily exchange rates (Frankfurter). The worker then needs outbound HTTPS to the provider.
          False: the worker never contacts it and clients use manual rates.
        '';
      };
      providerUrl = mkOption {
        type = types.str;
        default = "https://api.frankfurter.dev/v2";
        description = "Provider base URL with its API version (https, /v2).";
      };
      referenceProvider = mkOption {
        type = types.str;
        default = "ECB";
        description = "The provider whose rates are stored.";
      };
      fallback = mkOption {
        type = types.enum [
          "none"
          "blend"
        ];
        default = "none";
        description = "What to store for currencies the reference provider does not publish.";
      };
      backfillDays = mkOption {
        type = types.ints.between 1 365;
        default = 90;
        description = "Days of history loaded at start.";
      };
      publishUtc = mkOption {
        type = types.strMatching "([01][0-9]|2[0-3]):[0-5][0-9]";
        default = "16:30";
        description = "UTC time after which the latest rates are fetched, once a day.";
      };
    };

    scan = {
      provider = mkOption {
        type = types.nullOr (types.enum [ "anthropic" "openai-compatible" ]);
        default = null;
        description = ''
          The receipt reader on the server. null: off; the app's on-device reader still works and needs nothing from
          the server. `anthropic`: the hosted Claude API; the photos leave the host (read docs/06-privacy.md of
          Altirix/balance first). A reader added to the app downstream leaves this null and sets SCAN_PROVIDER and
          its own keys in `api.settings` (secrets in `environmentFile`).
        '';
      };
      anthropic = {
        apiKeyFile = mkOption {
          type = types.nullOr types.path;
          default = null;
          example = "/run/secrets/anthropic-api-key";
          description = "A file holding the Claude API key.";
        };
        model = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "The model. null: the API's default.";
        };
      };
      openaiCompatible = {
        baseUrl = mkOption {
          type = types.str;
          example = "https://gateway.example.com/v1";
          description = "Base URL of an OpenAI-compatible API, with its version path.";
        };
        model = mkOption {
          type = types.str;
          example = "vendor/vision-model";
          description = "The model. It must read images.";
        };
        sentTo = mkOption {
          type = types.str;
          example = "Example Provider";
          description = "Who reads the photos, in the app's privacy text.";
        };
        apiKeyFile = mkOption {
          type = types.nullOr types.path;
          default = null;
          description = "A file holding the API key. null: no key.";
        };
      };
    };

    accounts = {
      enable = mkEnableOption "accounts: passkeys that lock a member's payment details";
      origin = mkOption {
        type = types.str;
        default = cfg.baseUrl;
        defaultText = literalExpression "config.services.balance.baseUrl";
        description = ''
          PASSKEY_ORIGIN: the https origin people open Balance on, with no path. Passkeys are bound to it. Changing
          it makes every person sign in again with a recovery code.
        '';
      };
      sso = {
        enable = mkEnableOption "sign-in with an OpenID Connect provider. Register `<origin>/v1/accounts/sso/callback` there";
        issuer = mkOption {
          type = types.str;
          example = "https://idm.example.org/oauth2/openid/balance";
          description = "The issuer URL. Balance reads <issuer>/.well-known/openid-configuration.";
        };
        clientId = mkOption {
          type = types.str;
          default = "balance";
          description = "The client ID at the provider.";
        };
        clientSecretFile = mkOption {
          type = types.nullOr types.path;
          default = null;
          description = "A file holding the client secret. null: a public client (PKCE only).";
        };
        name = mkOption {
          type = types.str;
          default = "SSO";
          example = "Kanidm";
          description = "The name on the button, \"Continue with <name>\". At most 40 characters.";
        };
        only = mkOption {
          type = types.bool;
          default = false;
          description = "The provider is the only way in. Passkey sign-in, recovery codes and device codes close.";
        };
        allowedGroups = mkOption {
          type = types.listOf types.str;
          default = [ ];
          description = "Groups of the ID token's `groups` claim that may sign in. Empty: no check here.";
        };
        sessionDays = mkOption {
          type = types.ints.between 1 365;
          default = 30;
          description = "Days a session made through the provider lasts.";
        };
      };
    };
  };

  config = mkIf cfg.enable (mkMerge [
    {
      assertions = [
        {
          assertion = cfg.database.createLocally || cfg.database.urlFile != null;
          message = "services.balance: set database.urlFile, or database.createLocally = true.";
        }
        {
          assertion = !cfg.database.createLocally || cfg.database.urlFile == null;
          message = "services.balance: database.urlFile is only for an external database. Set database.createLocally = false, or remove it.";
        }
        {
          assertion = !cfg.backup.enable || cfg.database.createLocally;
          message = "services.balance: backup.enable dumps a local database only. Back up an external one where it runs.";
        }
        {
          assertion =
            cfg.storage.createLocally
            || (
              cfg.storage.s3.endpoint != null
              && cfg.storage.s3.accessKeyFile != null
              && cfg.storage.s3.secretKeyFile != null
            );
          message = "services.balance: with storage.createLocally = false, set storage.s3.endpoint, storage.s3.accessKeyFile and storage.s3.secretKeyFile.";
        }
        {
          assertion = cfg.scan.provider != "anthropic" || cfg.scan.anthropic.apiKeyFile != null;
          message = "services.balance: scan.provider = \"anthropic\" needs scan.anthropic.apiKeyFile.";
        }
        {
          assertion = !cfg.accounts.sso.enable || cfg.accounts.enable;
          message = "services.balance: accounts.sso needs accounts.enable.";
        }
        {
          assertion = lib.stringLength cfg.accounts.sso.name <= 40;
          message = "services.balance: accounts.sso.name is at most 40 characters.";
        }
        {
          assertion = cfg.reverseProxy == "caddy" || !cfg.openFirewall;
          message = "services.balance: openFirewall opens the ports of Caddy. It needs reverseProxy = \"caddy\"; open your own proxy's ports yourself.";
        }
        {
          assertion =
            cfg.trustedProxyHops > 0
            || lib.elem cfg.listen.host [
              "127.0.0.1"
              "::1"
              "localhost"
            ]
            || (cfg.api.settings.API_ACK_NO_PROXY or "false") == "true";
          message = "services.balance: listen.host is not a loopback address and trustedProxyHops is 0. The API refuses this (every user would share one rate limit). Set trustedProxyHops, or api.settings.API_ACK_NO_PROXY = \"true\" if clients really connect directly.";
        }
        {
          assertion = cfg.reverseProxy != "caddy" || cfg.trustedProxyHops >= 1;
          message = "services.balance: with reverseProxy = \"caddy\", Caddy is one proxy hop, so trustedProxyHops must be at least 1.";
        }
        {
          assertion = cfg.reverseProxy != "caddy" || (cfg.trustedProxyHops >= 2) == (cfg.trustedProxies != [ ]);
          message = "services.balance: with reverseProxy = \"caddy\", trustedProxyHops is 1 when clients connect to Caddy, and one more for each proxy in front of it, which trustedProxies must then list. Otherwise every user shares one rate limit, or the API believes an address a client wrote.";
        }
        {
          assertion = cfg.reverseProxy == "caddy" || (cfg.https && cfg.trustedProxies == [ ]);
          message = "services.balance: https and trustedProxies configure Caddy. With reverseProxy = \"none\", leave them as they are and set up your own proxy.";
        }
      ];

      users.users.${cfg.user} = {
        isSystemUser = true;
        inherit (cfg) group;
        home = stateDir;
      };
      users.groups.${cfg.group} = { };

      environment.systemPackages = [ balanceAdmin ];

      systemd.services.balance-migrate = {
        description = "Balance database migrations";
        wantedBy = [ "multi-user.target" ];
        after = [ "network-online.target" ] ++ dbUnits;
        wants = [ "network-online.target" ];
        requires = dbUnits;
        # The migration job reads only DATABASE_URL (loadMigrateConfig).
        environment = {
          NODE_ENV = "production";
        }
        // optionalAttrs cfg.database.createLocally { DATABASE_URL = databaseUrlOf dbOwner; };
        serviceConfig = hardening // asDbOwner // {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${envExec} ${lib.getExe' cfg.package "balance-migrate"}";
          LoadCredential = map (n: "${n}:${credentials.${n}.file}") (
            lib.filter (n: credentials ? ${n}) [ "database-url" ]
          );
        };
      };

      systemd.services.balance-api = {
        description = "Balance API";
        wantedBy = [ "multi-user.target" ];
        after = [ "network-online.target" ] ++ readyUnits ++ dbUnits;
        wants = [ "network-online.target" ];
        requires = readyUnits ++ dbUnits;
        environment = apiEnv;
        path = [ pkgs.curl ];
        serviceConfig = hardening // {
          Type = "simple";
          ExecStart = "${envExec} ${lib.getExe' cfg.package "balance-api"}";
          # The unit counts as started once the health route answers, so units ordered after it (Caddy) wait for a
          # working API.
          ExecStartPost = pkgs.writeShellScript "balance-api-ready" ''
            for _ in $(seq 1 90); do
              if curl -fsS -o /dev/null http://${apiAddress}/v1/healthz; then
                exit 0
              fi
              sleep 1
            done
            echo "the API did not answer /v1/healthz within 90 s" >&2
            exit 1
          '';
          TimeoutStartSec = 120;
          TimeoutStopSec = 20;
          Restart = "on-failure";
          RestartSec = 5;
          StateDirectory = "balance";
          StateDirectoryMode = "0750";
        };
      };

      systemd.services.balance-worker = {
        description = "Balance worker: recurring bills, exchange rates, retention, attachment clean up";
        wantedBy = [ "multi-user.target" ];
        after = [ "network-online.target" ] ++ readyUnits ++ dbUnits;
        wants = [ "network-online.target" ];
        requires = readyUnits ++ dbUnits;
        environment = workerEnv;
        serviceConfig = hardening // {
          Type = "simple";
          ExecStart = "${envExec} ${lib.getExe' cfg.package "balance-worker"}";
          TimeoutStopSec = 40;
          Restart = "on-failure";
          RestartSec = 10;
          StateDirectory = "balance";
          StateDirectoryMode = "0750";
          # The health file, written after each tick.
          RuntimeDirectory = "balance-worker";
        };
      };

      systemd.tmpfiles.settings.balance = mkIf cfg.storage.createLocally {
        ${filesDir}.d = {
          inherit (cfg) user group;
          mode = "0750";
        };
      };
    }

    (mkIf cfg.database.createLocally {
      services.postgresql = {
        enable = true;
        ensureDatabases = [ cfg.database.name ];
        ensureUsers = [ { name = dbOwner; } { name = cfg.user; } ];
      };

      users.users.${dbOwner} = {
        isSystemUser = true;
        group = dbOwner;
      };
      users.groups.${dbOwner} = { };

      # Before the migrations. A host that ran an older module has the database and its tables under `user`: they move.
      # Postgres lets every role connect to every database, so the other apps of the host lose that here.
      systemd.services.balance-db-owner = dbUnit ''
        ALTER DATABASE :"POSTGRES_DB" OWNER TO :"POSTGRES_USER";
        REASSIGN OWNED BY :"APP_DB_USER" TO :"POSTGRES_USER";
        REVOKE CONNECT, TEMPORARY ON DATABASE :"POSTGRES_DB" FROM PUBLIC;
      '' // {
        description = "Owner of the Balance database";
        after = dbUnits;
        requires = dbUnits;
        # Again on each start of the migrations: a restored database can have the owner and the rights of an old dump.
        partOf = [ "balance-migrate.service" ];
      };
      systemd.services.balance-migrate = {
        after = [ "balance-db-owner.service" ];
        requires = [ "balance-db-owner.service" ];
      };
      systemd.services.balance-db-role = dbUnit "\\i ${cfg.package}/share/balance/app-role.sql" // {
        description = "Rights of the API and the worker in the Balance database";
        after = [ "balance-migrate.service" ] ++ dbUnits;
        requires = [ "balance-migrate.service" ] ++ dbUnits;
      };
    })

    (mkIf cfg.backup.enable {
      systemd.tmpfiles.settings.balance.${cfg.backup.directory}.d = {
        user = dbOwner;
        group = dbOwner;
        mode = "0700";
      };

      systemd.services.balance-backup-migrate = {
        description = "Dump of the Balance database before its migrations";
        after = [ "balance-db-owner.service" ] ++ dbUnits;
        requires = [ "balance-db-owner.service" ] ++ dbUnits;
        environment = {
          NODE_ENV = "production";
          DATABASE_URL = databaseUrlOf dbOwner;
          DATABASE = cfg.database.name;
          BACKUP_DIR = cfg.backup.directory;
          KEEP_DAYS = toString cfg.backup.keepDays;
        };
        serviceConfig = removeAttrs hardening [ "LoadCredential" "EnvironmentFile" ] // asDbOwner // {
          Type = "oneshot";
          ExecStart = lib.getExe backup;
          RestrictAddressFamilies = [ "AF_UNIX" ];
          ReadWritePaths = [ cfg.backup.directory ];
        };
      };
      # Migrations only go forward. `wants`: a full disk does not keep the app off.
      systemd.services.balance-migrate = {
        wants = [ "balance-backup-migrate.service" ];
        after = [ "balance-backup-migrate.service" ];
      };
    })

    (mkIf (cfg.reverseProxy == "caddy") {
      services.caddy = {
        enable = true;
        globalConfig = mkIf (cfg.trustedProxies != [ ]) ''
          servers {
            trusted_proxies static ${lib.concatStringsSep " " cfg.trustedProxies}
          }
        '';
        virtualHosts.${siteAddress} = {
          # config/Caddyfile discards the access log (no client IPs in files); the site body carries that block.
          logFormat = null;
          extraConfig = "import ${site}";
        };
      };
      systemd.services.caddy = {
        after = [ "balance-api.service" ];
        wants = [ "balance-api.service" ];
      };
      networking = mkMerge [
        guard
        {
          firewall = mkIf cfg.openFirewall {
            allowedTCPPorts = [ 80 ] ++ optional cfg.https 443;
            allowedUDPPorts = optional cfg.https 443;
          };
        }
      ];
    })
  ]);
}
