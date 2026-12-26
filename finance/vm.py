import json

url = "http://finance.test"


def request(method, path, body=None, client="198.51.100.1", output="-"):
    data = f"--data '{json.dumps(body)}' -H 'Content-Type: application/json'" if body is not None else ""
    return (
        f"curl -fsS -X {method} -H 'X-Forwarded-For: {client}' -H \"Cookie: $(cat /tmp/cookie 2>/dev/null)\" "
        f"{data} -o {output} {url}/v1{path}"
    )


def sign_in(name, client="198.51.100.1"):
    """Signs in through Kanidm: the status and place of the last answer, and the cookies it set."""
    answer, cookie = machine.succeed(f"vm-sign-in sign-in {name} {client}").rstrip("\n").split("\n")
    return answer, cookie


def account_names():
    accounts = json.loads(machine.succeed(request("GET", "/accounts")))["accounts"]
    return sorted(account["name"] for account in accounts)


def add_account(name):
    value = {"date": "2020-01-01", "amount": 100000}
    account = {"name": name, "institution": "trading212", "type": "isa_stocks", "currency": "GBP", "value": value}
    machine.succeed(request("POST", "/accounts", account))


def check_apart():
    for user, own, other in [("balance", 8787, 8788), ("finance", 8788, 8787)]:
        machine.succeed(f"sudo -u {user} curl -fsS -o /dev/null http://127.0.0.1:{own}/v1/healthz")
        machine.fail(f"sudo -u {user} curl -fsS -o /dev/null http://127.0.0.1:{other}/v1/healthz")
    machine.succeed("sudo -u balance psql -d balance -c 'select 1'", "sudo -u finance psql -d finance -c 'select 1'")
    for user, other in [("balance", "finance"), ("finance", "balance")]:
        refused = machine.fail(f"sudo -u {user} psql -d {other} -c 'select 1' 2>&1")
        assert "permission denied for database" in refused, refused


def dumps():
    return machine.succeed("find /var/backup/finance -name 'finance-*.dump' | sort").split()


machine.wait_for_unit("finance-api.service", timeout=1800)
machine.wait_for_unit("balance-api.service", timeout=1800)
machine.wait_for_unit("caddy.service")
machine.wait_for_unit("kanidm.service", timeout=1800)

with subtest("each name reaches its own app"):
    assert "<title>Finance</title>" in machine.succeed(f"curl -fsS {url}/")
    # A client route is the app too, with the policy and no cache.
    headers = machine.succeed(f"curl -fsS -D - -o /dev/null {url}/accounts").lower()
    assert "default-src 'none'" in headers and "cache-control: no-cache" in headers, headers
    machine.succeed(f"curl -fsS {url}/v1/healthz | jq -e .ok")
    machine.succeed("curl -fsS http://balance.test/v1/healthz | jq -e '.status == \"ok\"'")
    assert "<title>Finance</title>" not in machine.succeed("curl -fsS http://balance.test/")
    machine.fail(f"curl -fsS {url}/assets/none.js")

with subtest("neither app reaches the other past Caddy, or its database"):
    check_apart()

with subtest("they stay apart after a rebuild that restarts all of it"):
    machine.succeed("/run/current-system/specialisation/rebuilt/bin/switch-to-configuration test", timeout=1800)
    machine.succeed("systemctl show postgresql --property=Environment | grep -q REBUILT=1")
    machine.succeed("nft list ruleset | grep -q 8081")
    check_apart()

with subtest("they stay apart after Balance's database is made again"):
    machine.succeed(
        "systemctl stop balance-api balance-worker balance-migrate",
        "sudo -u postgres dropdb balance",
        "sudo -u postgres createdb --owner=balance-migrate balance",
        "systemctl start balance-api balance-worker",
        timeout=1800,
    )
    check_apart()

with subtest("signing in with Kanidm, for the app's group only"):
    machine.succeed(f"curl -fsS {url}/v1/session | jq -e '.signedIn == false and .provider == \"Kanidm\"'")
    machine.succeed("vm-sign-in password ana", "vm-sign-in password ben")
    # Kanidm lets Ben through to the app, whose group Ben is not in.
    answer, cookie = sign_in("ben")
    assert answer == "303 https://finance.test/?sign-in=not_allowed", answer
    machine.succeed(f"printf %s '{cookie}' > /tmp/cookie")
    machine.fail(request("GET", "/accounts"))
    answer, cookie = sign_in("ana")
    assert answer == "303 https://finance.test/", answer
    machine.succeed(f"printf %s '{cookie}' > /tmp/cookie")
    assert account_names() == []
    machine.succeed(request("GET", "/connections") + " | jq -e .ready")

with subtest("the export"):
    add_account("First ISA")
    machine.succeed(request("GET", "/export", output="/tmp/export.zip"))
    assert "First ISA" in machine.succeed("unzip -p /tmp/export.zip accounts.csv")

with subtest("a dump before a release, not before a restart, and one on demand"):
    assert len(dumps()) == 1, dumps()
    machine.succeed("systemctl restart finance-api.service")
    assert len(dumps()) == 1, dumps()
    machine.succeed("echo older > /var/backup/finance/.release; sleep 1; systemctl restart finance-api.service")
    assert len(dumps()) == 2, dumps()
    # An old one goes with the next dump.
    machine.succeed(f"touch -d '20 days ago' {dumps()[0]}; sleep 1; systemctl start finance-backup.service")
    assert len(dumps()) == 2, dumps()
    machine.succeed("systemctl list-timers --all | grep finance-backup.timer")
    assert machine.succeed("stat -c '%a %U' /var/backup/finance").strip() == "700 finance"

with subtest("a restore brings the dump back and keeps what it replaced"):
    newest = dumps()[-1]
    add_account("Second ISA")
    assert account_names() == ["First ISA", "Second ISA"]
    # Something that is no dump changes nothing.
    machine.fail("finance-restore /etc/hostname")
    assert account_names() == ["First ISA", "Second ISA"]
    machine.succeed(f"finance-restore {newest}")
    check_apart()
    assert account_names() == ["First ISA"]
    kept = machine.succeed("sudo -u postgres psql -Atd finance_replaced -c 'select count(*) from accounts'")
    assert kept.strip() == "2", kept
    # The restored database takes a dump and a restore like the first one.
    add_account("Third ISA")
    machine.succeed("sleep 1; systemctl start finance-backup.service")
    machine.succeed(f"finance-restore {dumps()[-1]}")
    assert account_names() == ["First ISA", "Third ISA"]

with subtest("each client is limited by its own address"):
    start = (
        "curl -sS -o /dev/null -w '%{http_code}\\n' -H 'Origin: https://finance.test' -H 'Content-Type: application/json' "
        f"--data '{{\"from\": \"/\"}}' {url}/v1/session -H 'X-Forwarded-For: "
    )
    codes = machine.succeed(f"for _ in $(seq 41); do {start}198.51.100.2'; done").split()
    assert codes[0] == "200" and codes[-1] == "429", codes
    assert machine.succeed(f"{start}198.51.100.3'").strip() == "200"

# For whoever sizes a host: what each service holds, after some use.
units = "finance-api balance-api balance-worker postgresql caddy"
machine.log(machine.succeed(f"free -m; systemctl show {units} --property=Id,MemoryCurrent,MemoryPeak"))
