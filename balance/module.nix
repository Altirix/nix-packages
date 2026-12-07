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

  stateDir = "/var/lib/balance";
  filesDir = "${stateDir}/files";

  databaseUrl = "postgresql://${cfg.user}@localhost/${cfg.database.name}?host=/run/postgresql";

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
  };
  loadCredential = lib.mapAttrsToList (name: c: "${name}:${c.file}") credentials;

  envExec = pkgs.writeShellScript "balance-env-exec" ''
    set -eu
    ${lib.concatStrings (
      lib.mapAttrsToList (name: c: ''
        if [ -n "''${CREDENTIALS_DIRECTORY:-}" ] && [ -r "$CREDENTIALS_DIRECTORY/${name}" ]; then
          ${c.var}="$(cat "$CREDENTIALS_DIRECTORY/${name}")"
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
    LIMITS_FILE = toString cfg.limitsFile;
  }
  // optionalAttrs cfg.database.createLocally { DATABASE_URL = databaseUrl; }
  // storageEnv;

  scanEnv =
    if cfg.scan.provider == "ollama" then
      {
        SCAN_PROVIDER = "ollama";
        SCAN_RUNTIME_URL = "http://${cfg.scan.ollama.host}:${toString cfg.scan.ollama.port}/v1";
        SCAN_MODEL = cfg.scan.ollama.model;
      }
    else if cfg.scan.provider == "anthropic" then
      { SCAN_PROVIDER = "anthropic"; }
      // optionalAttrs (cfg.scan.anthropic.model != null) { SCAN_ANTHROPIC_MODEL = cfg.scan.anthropic.model; }
    else
      { };

  apiEnv =
    commonEnv
    // {
      API_ENV = "production";
      API_HOST = cfg.listen.host;
      API_PORT = toString cfg.listen.port;
      TRUSTED_PROXY_HOPS = toString cfg.trustedProxyHops;
      GROUP_CREATION = cfg.groupCreation;
    }
    // scanEnv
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

  dbUnits = optional cfg.database.createLocally "postgresql.service";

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
          ++ optional cfg.database.createLocally "After=postgresql.service"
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
        The system user of the API, the worker and the migration job. With a local database it is also the
        Postgres role (peer authentication over the unix socket), so the name of the role and of the user match.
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

    limitsFile = mkOption {
      type = types.path;
      default = "${cfg.package}/share/balance/limits.json";
      defaultText = literalExpression ''"''${config.services.balance.package}/share/balance/limits.json"'';
      description = ''
        Rate limits, quotas, instance caps and retention (config/limits.json of Altirix/balance). Read at start. To
        change a value, copy the file of the package, edit it and point this option at the copy.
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
        type = types.nullOr (
          types.enum [
            "ollama"
            "anthropic"
          ]
        );
        default = null;
        description = ''
          The receipt scan on the server. null: off (the app's on-device reader still works). `ollama`: a vision
          model on your own GPU through services.ollama. `anthropic`: the hosted Claude API; the photos leave the host
          (read docs/06-privacy.md of Altirix/balance first).
        '';
      };
      ollama = {
        configureService = mkOption {
          type = types.bool;
          default = true;
          description = ''
            Turn on services.ollama on this host, listening on `scan.ollama.host` and `port`, and pull the model.
            False: use an Ollama that runs elsewhere. For an NVIDIA card set `services.ollama.package =
            pkgs.ollama-cuda` yourself.
          '';
        };
        host = mkOption {
          type = types.str;
          default = "127.0.0.1";
          description = "Address of the Ollama server.";
        };
        port = mkOption {
          type = types.port;
          default = 11434;
          description = "Port of the Ollama server.";
        };
        model = mkOption {
          type = types.str;
          default = "qwen2.5vl:7b";
          description = ''
            The vision model. A starting point: run the evaluation of deploy/README.md of Altirix/balance to choose.
          '';
        };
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
        // optionalAttrs cfg.database.createLocally { DATABASE_URL = databaseUrl; };
        serviceConfig = hardening // {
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
        after = [
          "network-online.target"
          "balance-migrate.service"
        ]
        ++ dbUnits;
        wants = [ "network-online.target" ];
        requires = [ "balance-migrate.service" ] ++ dbUnits;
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
        after = [
          "network-online.target"
          "balance-migrate.service"
        ]
        ++ dbUnits;
        wants = [ "network-online.target" ];
        requires = [ "balance-migrate.service" ] ++ dbUnits;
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
        ensureUsers = [
          {
            name = cfg.user;
            ensureDBOwnership = cfg.database.name == cfg.user;
          }
        ];
      };
      assertions = [
        {
          assertion = cfg.database.name == cfg.user;
          message = "services.balance: with a local database, database.name must equal user (ensureDBOwnership gives a role the database of its own name).";
        }
      ];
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
      networking.firewall = mkIf cfg.openFirewall {
        allowedTCPPorts = [ 80 ] ++ optional cfg.https 443;
        allowedUDPPorts = optional cfg.https 443;
      };
    })

    (mkIf (cfg.scan.provider == "ollama" && cfg.scan.ollama.configureService) {
      services.ollama = {
        enable = true;
        inherit (cfg.scan.ollama) host port;
        loadModels = [ cfg.scan.ollama.model ];
        environmentVariables = {
          # One scan at a time on the GPU: the API queue is in front of it.
          OLLAMA_NUM_PARALLEL = "1";
          OLLAMA_MAX_LOADED_MODELS = "1";
          OLLAMA_KEEP_ALIVE = "10m";
        };
      };
      systemd.services.balance-api = {
        after = [ "ollama.service" ];
        wants = [ "ollama.service" ];
      };
    })
  ]);
}
