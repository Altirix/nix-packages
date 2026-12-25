# Balance's checks beside its packages (flake.nix `checks`, each a CI job): two smoke runs of the built programs in the
# build sandbox, the X-Forwarded-For Caddy hands the API, the module in three host configurations, and its assertions.
# All cheap next to the packages. The NixOS VM test (vm.nix) isn't one of them: it needs KVM to finish in reasonable
# time.
{ self, pkgs, nixpkgs }:
let
  inherit (pkgs) lib;
  own = self.packages.${pkgs.stdenv.hostPlatform.system};

  # A NixOS system with the module and `config`, evaluated, not built.
  evalSystem = config: nixpkgs.lib.nixosSystem {
    inherit (pkgs.stdenv.hostPlatform) system;
    modules = [
      self.nixosModules.balance
      {
        # Enough of a host to evaluate: no boot loader or disks are built.
        boot.loader.grub.enable = false;
        fileSystems."/" = { device = "/dev/null"; fsType = "ext4"; };
        system.stateVersion = "26.05";
      }
      config
    ];
  };

  configs = {
    # Everything on the host: Postgres, files, Caddy.
    local.services.balance = {
      enable = true;
      domain = "balance.example.org";
      groupCreation = "operator";
      openFirewall = true;
      demo.enable = true;
      # One value over the package's limits file.
      limits.quota.maxAttachmentBytesPerGroup = 1073741824;
      scan = {
        provider = "anthropic";
        anthropic = {
          apiKeyFile = "/run/secrets/anthropic-api-key";
          model = "claude-haiku-5-5";
        };
      };
    };
    # An existing Postgres and S3 store, another proxy in front.
    external.services.balance = {
      enable = true;
      domain = "balance.example.org";
      reverseProxy = "none";
      trustedProxyHops = 2;
      database = {
        createLocally = false;
        urlFile = "/run/secrets/balance-database-url";
      };
      storage = {
        createLocally = false;
        s3 = {
          endpoint = "http://garage.lan:3900";
          accessKeyFile = "/run/secrets/balance-s3-access";
          secretKeyFile = "/run/secrets/balance-s3-secret";
        };
      };
      scan = {
        provider = "anthropic";
        anthropic.apiKeyFile = "/run/secrets/anthropic-api-key";
      };
    };
    # Caddy as the file server behind a proxy that holds the certificate and the public name.
    proxied.services.balance = {
      enable = true;
      domain = "balance.example.org";
      https = false;
      trustedProxies = [ "192.0.2.1" ];
      trustedProxyHops = 2;
      openFirewall = true;
      # Accounts with OpenID Connect sign-in, and the OpenAI-compatible reader.
      accounts = {
        enable = true;
        sso = {
          enable = true;
          issuer = "https://idm.example.org/oauth2/openid/balance";
          clientSecretFile = "/run/secrets/balance-sso-secret";
          name = "Example SSO";
          allowedGroups = [ "a" "b" ];
        };
      };
      scan = {
        provider = "openai-compatible";
        openaiCompatible = {
          baseUrl = "https://gateway.example.com/v1";
          model = "vendor/vision-model";
          sentTo = "Example Provider";
          apiKeyFile = "/run/secrets/openai-api-key";
        };
      };
    };
  };

  # What the module generates for one configuration: the systemd units (no secret in them), the admin wrapper and,
  # with Caddy, the Caddy config (checked with `caddy adapt`, then by `extra` on adapted.json). The whole system is
  # evaluated, which runs every assertion, but not built: that would be a NixOS closure per CI job.
  moduleCheck = name: config: extra:
    let
      sys = evalSystem config;
      inherit (sys.config.systemd) units;
      unit = n: units.${n}.unit;
      caddy = sys.config.services.caddy;
    in
    pkgs.runCommand "balance-module-${name}" {
      toplevel = builtins.unsafeDiscardStringContext sys.config.system.build.toplevel.drvPath;
      api = unit "balance-api.service";
      worker = unit "balance-worker.service";
      migrate = unit "balance-migrate.service";
      admin = lib.findFirst (p: (p.name or "") == "balance-admin") null sys.config.environment.systemPackages;
      caddyConfig = if caddy.enable then caddy.configFile else "";
      nativeBuildInputs = [
        pkgs.caddy
        pkgs.jq
      ];
    } ''
      echo "system: $toplevel"
      for u in "$api" "$worker" "$migrate"; do
        for f in "$u"/*.service; do
          echo "== $f"
          grep -E '^(ExecStart|User|LoadCredential|Environment="(DATABASE_URL|OBJECT_STORAGE_DRIVER|API_HOST|GROUP_CREATION|DEMO_GROUP|SCAN_PROVIDER))' "$f" || true
          # No secret in the unit: credentials come in by file.
          if grep -qiE 'SECRET_KEY=|API_KEY=|DATABASE_URL=postgres(ql)?://[^@]*:[^@]*@' "$f"; then
            echo "a secret value is in $f" >&2
            exit 1
          fi
        done
      done
      test -x "$admin/bin/balance-admin"
      # The join links of `groups create` carry the site's address.
      grep -qF -- "--base-url ${lib.escapeShellArg sys.config.services.balance.baseUrl}" "$admin/bin/balance-admin"
      if [ -n "$caddyConfig" ]; then
        caddy adapt --config "$caddyConfig" --adapter caddyfile > adapted.json
        grep -q 'Content-Security-Policy' adapted.json
        grep -q 'flush_interval' adapted.json
        echo "Caddy config adapts"
      fi
      ${extra}
      touch $out
    '';

  # Invalid combinations must fail with the module's own message. Checked while evaluating, so `nix flake check
  # --no-build` catches them too.
  expectAssertion = name: config: needle:
    let
      messages = map (a: a.message) (lib.filter (a: !a.assertion) (evalSystem config).config.assertions);
    in
    assert lib.assertMsg (lib.any (lib.hasInfix needle) messages)
      "balance assertion ${name}: expected a message with '${needle}', got: ${builtins.toJSON messages}";
    lib.concatStringsSep "\n" messages;
  base = { enable = true; domain = "x.example"; };
in
{
  balance-smoke-open = import ./smoke.nix { inherit pkgs; server = own.balance-server; web = own.balance-web; };
  balance-smoke-operator = import ./smoke.nix {
    inherit pkgs;
    server = own.balance-server;
    web = own.balance-web;
    groupCreation = "operator";
    demo = "on";
    # The local configuration's merged limits file: the API refuses a file with a key it does not know.
    limitsFile = (evalSystem configs.local).config.systemd.services.balance-api.environment.LIMITS_FILE;
  };

  balance-forwarded-for = import ./forwarded-for.nix { inherit pkgs; server = own.balance-server; web = own.balance-web; };

  balance-module-local = moduleCheck "local" configs.local ''
    # https, and the Caddyfile's own X-Forwarded-For.
    jq -e '.apps.http.servers | to_entries | any(.value.listen | index(":443"))' adapted.json > /dev/null
    grep -q 'X-Forwarded-For' adapted.json
    if grep -q 'trusted_proxies' adapted.json; then exit 1; fi
    # The server reader: its id and model in the API's environment, its key as a credential, not in the unit.
    grep -q '^Environment="SCAN_PROVIDER=anthropic"' "$api/balance-api.service"
    grep -q '^Environment="SCAN_ANTHROPIC_MODEL=claude-haiku-5-5"' "$api/balance-api.service"
    grep -q '^LoadCredential=anthropic-api-key:/run/secrets/anthropic-api-key' "$api/balance-api.service"
    # The demo switch reaches the API, the worker and balance-admin.
    grep -q '^Environment="DEMO_GROUP=on"' "$api/balance-api.service"
    grep -q '^Environment="DEMO_GROUP=on"' "$worker/balance-worker.service"
    grep -qF -- '--setenv=DEMO_GROUP=on' "$admin/bin/balance-admin"
    # `limits` changes the value it names, and every other value stays the package's.
    limits=$(sed -n 's/^Environment="LIMITS_FILE=\(.*\)"$/\1/p' "$api/balance-api.service")
    jq -e '.quota.maxAttachmentBytesPerGroup == 1073741824' "$limits" > /dev/null
    diff <(jq -S 'del(.quota.maxAttachmentBytesPerGroup)' "$limits") \
      <(jq -S 'del(.quota.maxAttachmentBytesPerGroup)' ${own.balance-server}/share/balance/limits.json)
  '';
  balance-module-external = moduleCheck "external" configs.external ''
    # The demo is off by default, for all three.
    grep -q '^Environment="DEMO_GROUP=off"' "$api/balance-api.service"
    grep -q '^Environment="DEMO_GROUP=off"' "$worker/balance-worker.service"
    grep -qF -- '--setenv=DEMO_GROUP=off' "$admin/bin/balance-admin"
  '';
  balance-module-proxied = moduleCheck "proxied" configs.proxied ''
    # Plain HTTP only, no certificate asked for, the proxy trusted and its X-Forwarded-For left alone.
    jq -e '.apps.http.servers | to_entries | all(.value.listen == [":80"])' adapted.json > /dev/null
    if grep -q '"tls"' adapted.json; then exit 1; fi
    jq -e '[.apps.http.servers[].trusted_proxies.ranges[]] == ["192.0.2.1"]' adapted.json > /dev/null
    if grep -q 'X-Forwarded-For' adapted.json; then exit 1; fi
    echo "Caddy behind a proxy: port 80 only, 192.0.2.1 trusted"
    # Accounts and SSO: the origin and the provider in the API's environment, the secrets as credentials only.
    grep -q '^Environment="PASSKEY_ORIGIN=https://balance.example.org"' "$api/balance-api.service"
    grep -q '^Environment="SSO_ISSUER=https://idm.example.org/oauth2/openid/balance"' "$api/balance-api.service"
    grep -q '^Environment="SSO_CLIENT_ID=balance"' "$api/balance-api.service"
    grep -q '^Environment="SSO_ALLOWED_GROUPS=a,b"' "$api/balance-api.service"
    grep -q '^Environment="SSO_ONLY=false"' "$api/balance-api.service"
    grep -q '^LoadCredential=sso-client-secret:/run/secrets/balance-sso-secret' "$api/balance-api.service"
    grep -q '^Environment="SCAN_PROVIDER=openai-compatible"' "$api/balance-api.service"
    grep -q '^Environment="SCAN_OPENAI_BASE_URL=https://gateway.example.com/v1"' "$api/balance-api.service"
    grep -q '^LoadCredential=openai-api-key:/run/secrets/openai-api-key' "$api/balance-api.service"
    if grep -q 'SSO_CLIENT_SECRET=\|SCAN_OPENAI_API_KEY=' "$api/balance-api.service"; then exit 1; fi
  '';

  balance-assertions = pkgs.writeText "balance-assertions" (lib.concatStringsSep "\n\n" [
    (expectAssertion "storage" { services.balance = base // { storage.createLocally = false; }; } "storage.s3.endpoint")
    (expectAssertion "database" { services.balance = base // { database.createLocally = false; }; } "database.urlFile")
    (expectAssertion "backup" { services.balance = base // { database = { createLocally = false; urlFile = "/x"; }; backup.enable = true; }; } "local database only")
    (expectAssertion "anthropic" { services.balance = base // { scan.provider = "anthropic"; }; } "apiKeyFile")
    (expectAssertion "hops without a proxy" { services.balance = base // { trustedProxyHops = 2; }; } "trustedProxies must then list")
    (expectAssertion "a proxy without hops" { services.balance = base // { trustedProxies = [ "192.0.2.1" ]; }; } "trustedProxies must then list")
    (expectAssertion "caddy options without caddy" { services.balance = base // { reverseProxy = "none"; https = false; }; } "configure Caddy")
    (expectAssertion "sso without accounts" { services.balance = base // { accounts.sso = { enable = true; issuer = "https://idm.example.org"; }; }; } "accounts.sso needs accounts.enable")
  ]);
}
