import json

url = "http://finance.test"
password = "a password for the test"


def request(method, path, body=None, client="198.51.100.1", output="-"):
    data = f"--data '{json.dumps(body)}' -H 'Content-Type: application/json'" if body is not None else ""
    return (
        f"curl -fsS -X {method} -H 'X-Forwarded-For: {client}' -H \"Cookie: $(cat /tmp/cookie 2>/dev/null)\" "
        f"{data} -o {output} {url}/v1{path}"
    )


def sign_in(client="198.51.100.1", secret=password):
    body = json.dumps({"password": secret})
    return machine.succeed(
        f"curl -sS -o /dev/null -D /tmp/headers -w '%{{http_code}}' -H 'X-Forwarded-For: {client}' "
        f"-H 'Content-Type: application/json' --data '{body}' {url}/v1/session"
    ).strip()


def keep_cookie():
    machine.succeed("sed -n 's/^[Ss]et-[Cc]ookie: \\([^;]*\\).*/\\1/p' /tmp/headers | tr -d '\\r' > /tmp/cookie")


def account_names():
    accounts = json.loads(machine.succeed(request("GET", "/accounts")))["accounts"]
    return sorted(account["name"] for account in accounts)


def add_account(name):
    value = {"date": "2020-01-01", "amount": 100000}
    account = {"name": name, "institution": "trading212", "type": "isa_stocks", "currency": "GBP", "value": value}
    machine.succeed(request("POST", "/accounts", account))


def dumps():
    return machine.succeed("find /var/backup/finance -name 'finance-*.dump' | sort").split()


machine.wait_for_unit("finance-api.service", timeout=1800)
machine.wait_for_unit("balance-api.service", timeout=1800)
machine.wait_for_unit("caddy.service")

with subtest("each name reaches its own app"):
    assert "<title>Finance</title>" in machine.succeed(f"curl -fsS {url}/")
    # A client route is the app too, with the policy and no cache.
    headers = machine.succeed(f"curl -fsS -D - -o /dev/null {url}/accounts").lower()
    assert "default-src 'none'" in headers and "cache-control: no-cache" in headers, headers
    machine.succeed(f"curl -fsS {url}/v1/healthz | jq -e .ok")
    machine.succeed("curl -fsS http://balance.test/v1/healthz | jq -e '.status == \"ok\"'")
    assert "<title>Finance</title>" not in machine.succeed("curl -fsS http://balance.test/")
    machine.fail(f"curl -fsS {url}/assets/none.js")

with subtest("the password command, then signing in"):
    machine.succeed(f"printf '%s\\n%s\\n' '{password}' '{password}' | finance-set-password")
    code = sign_in()
    assert code == "204", code
    keep_cookie()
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
    assert account_names() == ["First ISA"]
    kept = machine.succeed("sudo -u postgres psql -Atd finance_replaced -c 'select count(*) from accounts'")
    assert kept.strip() == "2", kept
    # The restored database takes a dump and a restore like the first one.
    add_account("Third ISA")
    machine.succeed("sleep 1; systemctl start finance-backup.service")
    machine.succeed(f"finance-restore {dumps()[-1]}")
    assert account_names() == ["First ISA", "Third ISA"]

with subtest("each client is limited by its own address"):
    codes = [sign_in("198.51.100.2", "wrong") for _ in range(40)]
    assert "429" in codes, codes
    assert sign_in("198.51.100.3") == "204"
