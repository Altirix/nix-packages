# Balance's checks beside its packages (flake.nix `checks`, each a CI job): two smoke runs of the built programs in the
# build sandbox, the module in two host configurations, and its assertions. All cheap next to the packages. The NixOS
# VM test (vm.nix) isn't one of them: it needs KVM to finish in reasonable time.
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
      scan.provider = "ollama";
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
  };

  # What the module generates for one configuration: the systemd units (no secret in them), the admin wrapper and,
  # with Caddy, the Caddy config (checked with `caddy adapt`). The whole system is evaluated, which runs every
  # assertion, but not built: that would be a NixOS closure per CI job.
  moduleCheck = name: config:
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
      nativeBuildInputs = [ pkgs.caddy ];
    } ''
      echo "system: $toplevel"
      for u in "$api" "$worker" "$migrate"; do
        for f in "$u"/*.service; do
          echo "== $f"
          grep -E '^(ExecStart|User|LoadCredential|Environment="(DATABASE_URL|OBJECT_STORAGE_DRIVER|API_HOST|GROUP_CREATION|SCAN_PROVIDER))' "$f" || true
          # No secret in the unit: credentials come in by file.
          if grep -qiE 'SECRET_KEY=|API_KEY=|DATABASE_URL=postgres(ql)?://[^@]*:[^@]*@' "$f"; then
            echo "a secret value is in $f" >&2
            exit 1
          fi
        done
      done
      test -x "$admin/bin/balance-admin"
      if [ -n "$caddyConfig" ]; then
        caddy adapt --config "$caddyConfig" --adapter caddyfile > adapted.json
        grep -q 'Content-Security-Policy' adapted.json
        grep -q 'flush_interval' adapted.json
        echo "Caddy config adapts"
      fi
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
  };

  balance-module-local = moduleCheck "local" configs.local;
  balance-module-external = moduleCheck "external" configs.external;

  balance-assertions = pkgs.writeText "balance-assertions" (lib.concatStringsSep "\n\n" [
    (expectAssertion "storage" { services.balance = base // { storage.createLocally = false; }; } "storage.s3.endpoint")
    (expectAssertion "database" { services.balance = base // { database.createLocally = false; }; } "database.urlFile")
    (expectAssertion "anthropic" { services.balance = base // { scan.provider = "anthropic"; }; } "apiKeyFile")
  ]);
}
