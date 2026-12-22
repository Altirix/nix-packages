"""Signs a person in to Finance through Kanidm, as a browser does, and prints the cookie of the session (vm.nix).

vm-sign-in.py password <name>            gives the person the test's password
vm-sign-in.py sign-in <name> <address>   signs in from that client address: the status and place of the callback's
                                         answer, then the cookies it set
"""

import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

KANIDM = os.environ["KANIDM_URL"]
FINANCE = os.environ["FINANCE_URL"]
ORIGIN = os.environ["FINANCE_ORIGIN"]
PASSWORD = "a made up phrase for the test"


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


opener = urllib.request.build_opener(NoRedirect)


def call(method, url, body=None, headers=None):
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(url, data, {"Content-Type": "application/json", **(headers or {})}, method=method)
    try:
        answer = opener.open(request)
    except urllib.error.HTTPError as error:
        answer = error
    text = answer.read().decode()
    if answer.status >= 400 and url.startswith(KANIDM):
        sys.exit(f"{method} {url}: {answer.status} {text}")
    return answer, json.loads(text) if text.startswith(("{", "[", '"')) else text


def kanidm_token(name, password):
    start = {"init2": {"username": name, "issue": "token", "privileged": True}}
    session = {}
    for step in (start, {"begin": "password"}, {"cred": {"password": password}}):
        answer, body = call("POST", f"{KANIDM}/v1/auth", {"step": step}, session)
        session = session or {"X-KANIDM-AUTH-SESSION-ID": answer.headers["X-KANIDM-AUTH-SESSION-ID"]}
    return {"Authorization": f"Bearer {body['state']['success']}"}


def set_password(name):
    with open(os.environ["IDM_ADMIN_PASSWORD_FILE"]) as file:
        admin = kanidm_token("idm_admin", file.read().strip())
    # Kanidm wants a second factor by default, which has no place in this test.
    policy = f"{KANIDM}/v1/group/idm_all_persons/_attr/credential_type_minimum"
    call("PUT", policy, ["any"], admin)
    token = call("GET", f"{KANIDM}/v1/person/{name}/_credential/_update", None, admin)[1][0]
    call("POST", f"{KANIDM}/v1/credential/_update", [{"password": PASSWORD}, token], admin)
    call("POST", f"{KANIDM}/v1/credential/_commit", token, admin)


def cookies(answer):
    return "; ".join(cookie.split(";")[0] for cookie in answer.headers.get_all("Set-Cookie", []))


def sign_in(name, address):
    person = kanidm_token(name, PASSWORD)
    client = {"X-Forwarded-For": address, "Origin": ORIGIN}
    started, body = call("POST", f"{FINANCE}/v1/session", {"from": "/"}, client)
    if started.status >= 400:
        sys.exit(f"{started.status} {body}")
    # The address is Kanidm's page for a person. The same question at its API needs no HTML read.
    page = f"{KANIDM}/ui/oauth2?"
    if not body["url"].startswith(page):
        sys.exit(f"Finance sent the browser to {body['url']}")
    answer, body = call("GET", body["url"].replace(page, f"{KANIDM}/oauth2/authorise?", 1), None, person)
    if isinstance(body, dict) and "ConsentRequested" in body:
        consent = urllib.parse.quote(body["ConsentRequested"]["consent_token"])
        answer, body = call("GET", f"{KANIDM}/oauth2/authorise/permit?token={consent}", None, person)
    back = answer.headers["Location"]
    if not back.startswith(f"{ORIGIN}/v1/session/callback?"):
        sys.exit(f"Kanidm sent the browser to {back}")
    answer, _ = call("GET", back.replace(ORIGIN, FINANCE, 1), None, {**client, "Cookie": cookies(started)})
    print(answer.status, answer.headers["Location"])
    print(cookies(answer))


if sys.argv[1] == "password":
    set_password(sys.argv[2])
else:
    sign_in(sys.argv[2], sys.argv[3])
