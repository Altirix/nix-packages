# NixOS VM test of services.balance: boots a host with everything local (Postgres, files, Caddy), waits for the
# migration job, the API and the worker, checks the API and the web app through Caddy (with the CSP header), makes a
# group with balance-admin and joins it through the API, and opens the public demo group. Needs KVM in practice:
# under plain emulation it took 11 minutes. Not a flake check, so CI doesn't run it: nix build -L .#balance-vm-test (flake.nix).
{ self, pkgs }:
pkgs.testers.runNixOSTest {
  name = "balance";

  nodes.machine =
    { pkgs, ... }:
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
      };
      networking.hosts."127.0.0.1" = [ "balance.localhost" ];

      environment.systemPackages = [
        pkgs.curl
        pkgs.jq
      ];
      virtualisation.memorySize = 2048;
      virtualisation.cores = 2;
    };

  testScript = ''
    import re

    machine.wait_for_unit("postgresql.service")
    machine.wait_for_unit("balance-migrate.service")
    machine.wait_for_unit("balance-api.service")
    machine.wait_for_unit("balance-worker.service")
    machine.wait_for_unit("caddy.service")

    with subtest("migrations ran"):
        tables = machine.succeed("sudo -u balance psql -d balance -Atc \"select count(*) from information_schema.tables where table_schema = 'public'\"")
        assert int(tables.strip()) >= 5, tables

    with subtest("API health through Caddy"):
        machine.wait_until_succeeds("curl -fsSk https://balance.localhost/v1/healthz | jq -e '.status == \"ok\"'", timeout=120)

    with subtest("web app with its CSP"):
        headers = machine.succeed("curl -fsSk -D - -o /dev/null https://balance.localhost/")
        assert "default-src 'none'" in headers, headers
        assert re.search(r"(?i)cache-control: no-cache", headers), headers

    with subtest("closed group creation"):
        code = machine.succeed("curl -sk -o /dev/null -w '%{http_code}' -X POST -H 'Authorization: Bearer AAAAAAAAAAAAAAAAAAAAAA' -H 'Content-Type: application/json' --data '{}' https://balance.localhost/v1/groups")
        assert code.strip() == "403", code

    with subtest("balance-admin groups create, then a join through the API"):
        out = machine.succeed("balance-admin groups create --name VM --currency EUR --member Alice --member Bob")
        # The link starts with the module's baseUrl, no --base-url was given.
        m = re.search(r"https://balance\.localhost/g#t=([^&\s]+)&g=([0-9a-f-]+)", out)
        assert m, out
        token, group = m.group(1), m.group(2)
        machine.succeed(f"curl -fsSk -H 'Authorization: Bearer {token}' https://balance.localhost/v1/groups/{group} | jq -e '.name == \"VM\"'")
        machine.succeed("balance-admin stats")

    with subtest("public demo group"):
        machine.succeed("curl -fsSk https://balance.localhost/v1/demo | jq -e '.group_id and .token'")
        machine.succeed("balance-admin demo status --json | jq -e '.demo_group == \"on\" and .group_id != null'")

    with subtest("worker ticks"):
        machine.wait_until_succeeds("test -e /run/balance-worker/alive", timeout=120)
  '';
}
