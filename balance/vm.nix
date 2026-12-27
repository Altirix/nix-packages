# NixOS VM test of services.balance: boots a host with everything local (Postgres, files, Caddy) on the release before
# this one, makes a group, switches to this flake's release and finds the dump made before its migrations. There it checks the API and the web app through Caddy (with the CSP header), makes a
# group with balance-admin and joins it through the API, and opens the public demo group. Needs KVM in practice:
# under plain emulation it took 11 minutes. Not a flake check, so CI doesn't run it: nix build -L .#balance-vm-test (flake.nix).
{ self, pkgs }:
let
  previous = pkgs.callPackage ./. {
    release = {
      version = "0.8.0";
      rev = "4868bce74f20576da42fc3c284b85aeff99cd46f"; # v0.8.0
      hash = "sha256-ApBRYqvYDgpc7wj9gSkIqREO+qbMVXwU8eIcQP4kiCU=";
      pnpmDepsHash = "sha256-z+up2M9nPfeLJVnj95sq544kmjaCL0+6Ida3dIlAack=";
    };
  };
in
pkgs.testers.runNixOSTest {
  name = "balance";

  nodes.machine =
    { lib, pkgs, ... }:
    {
      imports = [ self.nixosModules.balance ];

      services.balance = {
        enable = true;
        # Caddy gives *.localhost a certificate of its own CA, no ACME.
        domain = "balance.localhost";
        groupCreation = "operator";
        demo.enable = true;
        # The VM has no internet.
        rates.enable = false;
        # A key that nothing is sent with: balance-admin has to start with a credential too.
        scan = {
          provider = "anthropic";
          anthropic.apiKeyFile = "${pkgs.writeText "scan-key" "test"}";
        };
        package = lib.mkDefault previous.balance-server;
        webPackage = lib.mkDefault previous.balance-web;
      };
      # The update, as a deploy does it.
      specialisation.update.configuration.services.balance = {
        package = self.packages.${pkgs.stdenv.hostPlatform.system}.balance-server;
        webPackage = self.packages.${pkgs.stdenv.hostPlatform.system}.balance-web;
      };
      networking.hosts."127.0.0.1" = [ "balance.localhost" ];

      environment.systemPackages = [
        pkgs.curl
        pkgs.jq
      ];
      # Without KVM, initdb and Node's start outlast their timeouts.
      systemd.services.postgresql.serviceConfig.TimeoutStartSec = lib.mkForce "15min";
      systemd.services.balance-api.serviceConfig.TimeoutStartSec = lib.mkForce "15min";
      virtualisation.memorySize = 2048;
      virtualisation.cores = 2;
    };

  testScript = ''
    import re

    dumps_dir = "/var/backup/balance"


    def dumps():
        return machine.succeed(f"find {dumps_dir} -name 'balance-*.dump' | sort").split()


    def psql(query, database="balance", user="balance"):
        return f"sudo -u {user} psql -v ON_ERROR_STOP=1 -d {database} -Atc \"{query}\""


    def sql(query, **where):
        return machine.succeed(psql(query, **where)).strip()


    def wait_for_balance():
        for unit in ["balance-migrate", "balance-api", "balance-worker", "caddy"]:
            machine.wait_for_unit(f"{unit}.service", timeout=1800)


    def make_group(name):
        out = machine.succeed(f"balance-admin groups create --name {name} --currency EUR --member Alice --member Bob")
        # The link starts with the module's baseUrl, no --base-url was given.
        m = re.search(r"https://balance\.localhost/g#t=([^&\s]+)&g=([0-9a-f-]+)", out)
        assert m, out
        return m.group(1), m.group(2)


    def join(name, token, group):
        machine.succeed(f"curl -fsSk -H 'Authorization: Bearer {token}' https://balance.localhost/v1/groups/{group} | jq -e '.name == \"{name}\"'")


    wait_for_balance()

    with subtest("the update dumps the database before it migrates"):
        old_token, old_group = make_group("Before")
        before = dumps()
        machine.succeed("systemctl restart balance-migrate.service")
        assert dumps() == before, "a start without a pending migration made a dump"
        assert sql("select count(*) from information_schema.columns where column_name = 'existing_only'") == "0"
        # As an older module left it: the service user owns the database, its tables and the dumps.
        machine.succeed("systemctl stop balance-db-owner.service")
        sql("reassign owned by \\\"balance-migrate\\\" to balance", user="postgres")
        machine.succeed(f"chown -R balance {dumps_dir}")
        assert sql("select tableowner from pg_tables where tablename = 'events'") == "balance"
        # Older than keepDays: they go with the next dump.
        for dump in before:
            machine.succeed(f"touch -d '20 days ago' {dump}")

        machine.succeed("/run/current-system/specialisation/update/bin/switch-to-configuration test >&2", timeout=1800)
        wait_for_balance()
        machine.succeed("systemctl show -p ExecStart balance-api.service | grep balance-server-${self.packages.${pkgs.stdenv.hostPlatform.system}.balance-server.version}")
        assert sql("select count(*) from information_schema.columns where column_name = 'existing_only'") == "1"
        made = dumps()
        assert len(made) == 1 and made[0] not in before, f"before: {before}, after: {made}"
        assert machine.succeed(f"stat -c '%a %U' {dumps_dir}").strip() == "700 balance-migrate"

    with subtest("the service user writes rows, and owns nothing"):
        assert sql("select count(*) from pg_class where relowner = 'balance'::regrole") == "0"
        assert sql("select pg_get_userbyid(datdba) from pg_database where datname = 'balance'") == "balance-migrate"
        assert sql("select rolsuper from pg_roles where rolname = 'balance'") == "f"
        machine.fail(psql("alter table events disable trigger all"))
        machine.fail(psql("update events set seq = seq"))
        machine.fail("sudo -u balance ls " + dumps_dir)

    with subtest("no other role of the server connects to the database"):
        machine.succeed("sudo -u postgres createuser caddy")
        sql("select 1", database="postgres", user="caddy")
        machine.fail(psql("select 1", user="caddy"))

    with subtest("only Caddy and the service reach the API's port"):
        health = "curl -fsS -o /dev/null http://127.0.0.1:8787/v1/healthz"
        for user in ["caddy", "balance", "root"]:
            machine.succeed(f"sudo -u {user} {health}")
        machine.fail(f"sudo -u nobody {health}")
        machine.succeed("systemctl reload firewall.service")
        machine.succeed(f"sudo -u caddy {health}")
        machine.fail(f"sudo -u nobody {health}")

    with subtest("the dump holds the group and the schema from before the update"):
        machine.succeed("sudo -u postgres createdb -O balance-migrate dumped")
        machine.succeed(f"sudo -u balance-migrate pg_restore --no-owner --exit-on-error -d dumped {made[0]}")
        assert sql("select count(*) from information_schema.columns where column_name = 'existing_only'", database="dumped", user="balance-migrate") == "0"
        assert sql(f"select count(*) from groups where id = '{old_group}'", database="dumped", user="balance-migrate") == "1"

    with subtest("migrations ran"):
        tables = machine.succeed("sudo -u balance psql -d balance -Atc \"select count(*) from information_schema.tables where table_schema = 'public'\"")
        assert int(tables.strip()) >= 5, tables

    with subtest("API health through Caddy"):
        machine.wait_until_succeeds("curl -fsSk https://balance.localhost/v1/healthz | jq -e '.status == \"ok\" and .version == \"${self.packages.${pkgs.stdenv.hostPlatform.system}.balance-server.version}\"'", timeout=120)

    with subtest("web app with its CSP"):
        headers = machine.succeed("curl -fsSk -D - -o /dev/null https://balance.localhost/")
        assert "default-src 'none'" in headers, headers
        assert re.search(r"(?i)cache-control: no-cache", headers), headers

    with subtest("closed group creation"):
        code = machine.succeed("curl -sk -o /dev/null -w '%{http_code}' -X POST -H 'Authorization: Bearer AAAAAAAAAAAAAAAAAAAAAA' -H 'Content-Type: application/json' --data '{}' https://balance.localhost/v1/groups")
        assert code.strip() == "403", code

    with subtest("balance-admin groups create, then a join through the API"):
        join("Before", old_token, old_group)
        join("VM", *make_group("VM"))
        machine.succeed("balance-admin stats")

    with subtest("a dump goes back as the README says, with the same rights"):
        machine.succeed(
            "systemctl stop balance-api balance-worker balance-migrate",
            f"sudo -u balance-migrate pg_dump --format=custom --file={dumps_dir}/now balance",
            "sudo -u postgres dropdb balance",
            "sudo -u postgres createdb --owner=balance-migrate balance",
            f"cat {dumps_dir}/now | sudo -u balance-migrate pg_restore --no-owner --exit-on-error --dbname=balance",
            # A dump from an older module that kept its owner.
            "sudo -u postgres psql -d balance -c 'reassign owned by \"balance-migrate\" to balance'",
            "systemctl start balance-api balance-worker",
            timeout=1800,
        )
        join("Before", old_token, old_group)
        machine.fail(psql("alter table events disable trigger all"))
        machine.fail(psql("select 1", user="caddy"))

    with subtest("public demo group"):
        machine.succeed("curl -fsSk https://balance.localhost/v1/demo | jq -e '.group_id and .token'")
        machine.succeed("balance-admin demo status --json | jq -e '.demo_group == \"on\" and .group_id != null'")

    with subtest("worker ticks"):
        machine.wait_until_succeeds("test -e /run/balance-worker/alive", timeout=120)
  '';
}
