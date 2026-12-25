"""Checks every package in upstream.toml against its upstream (.github/workflows/upstream.yml).

A release counts once it has been out for WAIT_DAYS, so one that is pulled or found to be malicious soon after it came
out is never packaged. Until then the newest older one counts, and a package that already has a newer one is left alone. The repo owner's own projects (OWN) don't wait.

A package with `bump = "nix-update"` that is behind gets a pull request on upstream/<package>, refreshed when upstream
moves again, and CI is started on it. A branch that holds anything but this script's own commit is never pushed to: a
repair made by hand stays, and the report says so. Any other package that is behind gets an issue labelled `upstream`, retitled
when upstream moves again. A package whose lookup or bump fails is reported and the run fails at the end, the others
still go ahead.

`--dry-run` only prints what's packaged and what's upstream.
"""

import json
import os
import re
import subprocess
import sys
import tomllib
import urllib.parse
import urllib.request
from datetime import UTC, datetime, timedelta

SYSTEM = "x86_64-linux"
LABEL = "upstream"
WAIT_DAYS = 7
# Whose GitHub repositories are taken without the wait: it guards against other people's bad releases.
OWN = "Altirix"
BOT_NAME = "github-actions[bot]"
BOT_EMAIL = "41898282+github-actions[bot]@users.noreply.github.com"


def run(*args, capture=True, check=True):
    result = subprocess.run(args, check=check, text=True, capture_output=capture)
    return result.stdout.strip() if capture else ""


def fetch_json(url):
    # Only the https registry and GitLab URLs built below, never one read from elsewhere.
    request = urllib.request.Request(url, headers={"User-Agent": "nix-packages-upstream-check"})  # noqa: S310
    with urllib.request.urlopen(request, timeout=30) as response:  # noqa: S310
        return json.load(response)


def gh_api(path):
    return json.loads(run("gh", "api", path))


def nix_update(*args):
    run("nix", "run", "--inputs-from", ".", "nixpkgs#nix-update", "--", "--flake", *args, capture=False)


def current(name, spec):
    return run("nix", "eval", "--raw", f".#packages.{SYSTEM}.{name}.{spec.get('current', 'version')}")


def version_key(version):
    """What sorts versions, or None for a prerelease or anything else that isn't plain numbers."""
    return tuple(int(part) for part in version.split(".")) if re.fullmatch(r"\d+(\.\d+)*", version) else None


def newest(releases, cutoff):
    """The highest of the (version, time published, link) released before `cutoff`, None when all are too new."""
    releases = [r for r in releases if version_key(r[0])]
    if not releases:
        raise ValueError("no release found upstream")
    old_enough = [r for r in releases if datetime.fromisoformat(r[1]) <= cutoff]
    if not old_enough:
        return None
    version, _, link = max(old_enough, key=lambda r: version_key(r[0]))
    return version, link


def npm_releases(name):
    package = fetch_json(f"https://registry.npmjs.org/{name}")
    # A version above the `latest` tag is one the maintainers don't give out yet, or took back.
    top = version_key(package["dist-tags"]["latest"])
    for version, manifest in package["versions"].items():
        key = version_key(version)
        if key and not manifest.get("deprecated") and (top is None or key <= top):
            yield version, package["time"][version], f"https://www.npmjs.com/package/{name}/v/{version}"


def pypi_releases(name):
    for version, files in fetch_json(f"https://pypi.org/pypi/{name}/json")["releases"].items():
        files = [f for f in files if not f["yanked"]]
        if files:
            # Files can be added to a release later, the last one counts.
            published = max(f["upload_time_iso_8601"] for f in files)
            yield version, published, f"https://pypi.org/project/{name}/{version}/"


def github_releases(repo, tag_regex):
    for release in gh_api(f"repos/{repo}/releases?per_page=100"):
        match = re.fullmatch(tag_regex, release["tag_name"])
        if match and not release["draft"] and not release["prerelease"]:
            yield match.group(1), release["published_at"], release["html_url"]


def github_branch_commit(repo, branch, cutoff):
    """What `branch` pointed at by `cutoff`. Only first parents: a commit merged since then can have an older date."""
    sha = branch
    while True:
        page = gh_api(f"repos/{repo}/commits?per_page=100&sha={urllib.parse.quote(sha, safe='')}")
        commits = {c["sha"]: c for c in page}
        sha = page[0]["sha"]
        while sha in commits:
            commit = commits[sha]
            if datetime.fromisoformat(commit["commit"]["committer"]["date"]) <= cutoff:
                return sha
            if not commit["parents"]:
                return None
            sha = commit["parents"][0]["sha"]


def gitlab_api(path, rest):
    project = urllib.parse.quote(path, safe="")
    return fetch_json(f"https://gitlab.com/api/v4/projects/{project}/repository/{rest}")


def cutoff_for(spec, now):
    """The time a version of this package must have been out by."""
    repo = spec.get("github-release") or spec.get("github-branch") or ""
    own = repo.split("/")[0].lower() == OWN.lower()
    return now if own else now - timedelta(days=WAIT_DAYS)


def latest(spec, cutoff):
    """The newest upstream version (or commit) from before `cutoff` and a link to it, None when there is none."""
    if "npm" in spec:
        return newest(npm_releases(spec["npm"]), cutoff)
    if "pypi" in spec:
        return newest(pypi_releases(spec["pypi"]), cutoff)
    if "github-release" in spec:
        return newest(github_releases(spec["github-release"], spec.get("tag-regex", "(.+)")), cutoff)
    if "github-branch" in spec:
        repo = spec["github-branch"]
        sha = github_branch_commit(repo, spec.get("branch", "HEAD"), cutoff)
        return sha and (sha, f"https://github.com/{repo}/commit/{sha}")
    if "gitlab-branch" in spec:
        path = spec["gitlab-branch"]
        query = urllib.parse.urlencode(
            {"ref_name": spec["branch"], "until": cutoff.isoformat(), "first_parent": "true", "per_page": 1}
        )
        commits = gitlab_api(path, f"commits?{query}")
        return (commits[0]["id"], f"https://gitlab.com/{path}/-/commit/{commits[0]['id']}") if commits else None
    raise ValueError("no upstream source")


def commit_time(spec, sha):
    if "github-branch" in spec:
        date = gh_api(f"repos/{spec['github-branch']}/commits/{sha}")["commit"]["committer"]["date"]
    else:
        date = gitlab_api(spec["gitlab-branch"], f"commits/{sha}")["committed_date"]
    return datetime.fromisoformat(date)


def is_commit(spec):
    return "github-branch" in spec or "gitlab-branch" in spec


def short(spec, version):
    return version[:10] if is_commit(spec) else version


def up_to_date(spec, now, new):
    """Whether what's packaged is `new` or newer (bumped by hand before the wait was over)."""
    if is_commit(spec):
        # A packaged commit may be a prefix (kicad-master's version is its first 10 characters).
        return new.startswith(now) or commit_time(spec, now) >= commit_time(spec, new)
    now_key = version_key(now)
    return now == new or (now_key is not None and now_key >= version_key(new))


def package_file(name):
    position = run("nix", "eval", "--raw", f".#packages.{SYSTEM}.{name}.meta.position")
    return os.path.relpath(position.rsplit(":", 1)[0].split("-source/", 1)[1])


def move_lockfile(name, repo, old, new):
    """Points the package-lock.json the package fetches from `repo` at the commit of release `new`."""
    path = package_file(name)
    text = open(path).read()
    pattern = re.compile(
        r'(# Release )' + re.escape(old) + r'(\.\n\s*url = "https://raw\.githubusercontent\.com/' + re.escape(repo)
        + r'/)[0-9a-f]{40}(/package-lock\.json";\n\s*hash = ")[^"]+(")'
    )
    if not pattern.search(text):
        raise ValueError(f"{path}: no lockfile from {repo} for release {old}")
    for tag in (f"v{new}", new):
        try:
            sha = gh_api(f"repos/{repo}/commits/{tag}")["sha"]
            break
        except subprocess.CalledProcessError:
            continue
    else:
        raise ValueError(f"{repo} has no tag v{new} or {new}")
    url = f"https://raw.githubusercontent.com/{repo}/{sha}/package-lock.json"
    hash_ = json.loads(run("nix", "store", "prefetch-file", "--json", "--hash-type", "sha256", url))["hash"]
    text = pattern.sub(lambda m: f"{m[1]}{new}{m[2]}{sha}{m[3]}{hash_}{m[4]}", text)
    open(path, "w").write(text)


def open_numbers(kind, *args):
    return json.loads(run("gh", kind, "list", "--state", "open", "--json", "number,title", *args))


def remote_branch(branch):
    """The commit `branch` is at on origin, fetched, or an empty string when it doesn't exist."""
    line = run("git", "ls-remote", "origin", f"refs/heads/{branch}")
    if not line:
        return ""
    sha = line.split()[0]
    run("git", "fetch", "-q", "origin", sha, capture=False)
    return sha


def changed_by_hand(sha, base):
    """Whether the branch at `sha` holds anything but one commit of this script on top of `base`."""
    # The committer too: an amended commit keeps its author.
    commits = run("git", "log", "--format=%ae %ce", f"origin/{base}..{sha}").splitlines()
    return bool(commits) and commits != [f"{BOT_EMAIL} {BOT_EMAIL}"]


def pull_request(name, spec, now, new, link, base):
    """Opens or refreshes the pull request bumping `name` to `new`, on its own branch off `base`.

    Returns a note for the report when it leaves the branch as it is.
    """
    title = f"{name}: {short(spec, now)} -> {short(spec, new)}"
    branch = f"upstream/{name}"
    existing = open_numbers("pr", "--head", branch)
    if any(pr["title"] == title for pr in existing):
        print(f"{name}: pull request already open for {short(spec, new)}")
        return None
    proposed = version_key(existing[0]["title"].rsplit(" ", 1)[-1]) if existing else None
    if proposed and proposed > version_key(new):
        return f"#{existing[0]['number']} is open for a newer one"
    head = remote_branch(branch)
    if head and changed_by_hand(head, base):
        where = f"#{existing[0]['number']}" if existing else f"`{branch}` (no open pull request, delete it to get a new one)"
        return f"kept the commits made by hand on {where}"
    run("git", "checkout", "-B", branch, f"origin/{base}", capture=False)
    nix_update("--version", new, name)
    if "lockfile" in spec:
        move_lockfile(name, spec["lockfile"], now, new)
        # The npm dependencies again, from the release's lockfile.
        nix_update("--version", "skip", name)
    run("git", "commit", "-qam", title, capture=False)
    # Refused when someone pushed since the check above. An empty `head` means the branch must not exist.
    run("git", "push", f"--force-with-lease=refs/heads/{branch}:{head}", "origin", f"HEAD:refs/heads/{branch}", capture=False)
    body = f"Upstream: {link}\n\nOpened by `.github/workflows/upstream.yml`. CI builds it; a patch that no longer applies fails there."
    if existing:
        run("gh", "pr", "edit", str(existing[0]["number"]), "--title", title, "--body", body, capture=False)
    else:
        run("gh", "pr", "create", "--head", branch, "--base", base, "--title", title, "--body", body, capture=False)
    run("gh", "workflow", "run", "release.yml", "--ref", branch, capture=False)
    run("git", "checkout", "-q", base, capture=False)
    return None


def issue(name, spec, now, new, link):
    """Opens or retitles the issue saying `name` is behind."""
    title = f"{name}: {short(spec, now)} -> {short(spec, new)}"
    existing = [i for i in open_numbers("issue", "--label", LABEL) if i["title"].startswith(f"{name}: ")]
    if any(i["title"] == title for i in existing):
        print(f"{name}: issue already open for {short(spec, new)}")
        return
    body = (
        f"Upstream: {link}\n\nPackaged: `{now}`\n\nThis one isn't bumped automatically (upstream.toml says why), "
        "update it by hand. Opened by `.github/workflows/upstream.yml`, retitled when upstream moves again."
    )
    if existing:
        run("gh", "issue", "edit", str(existing[0]["number"]), "--title", title, "--body", body, capture=False)
    else:
        run("gh", "issue", "create", "--label", LABEL, "--title", title, "--body", body, capture=False)


def main():
    dry_run = "--dry-run" in sys.argv[1:]
    with open("upstream.toml", "rb") as f:
        packages = tomllib.load(f)
    base = os.environ.get("BASE", "main")
    if not dry_run:
        run("git", "config", "user.name", BOT_NAME, capture=False)
        run("git", "config", "user.email", BOT_EMAIL, capture=False)
        run("gh", "label", "create", LABEL, "--force", "--color", "c5def5",
            "--description", "a newer upstream version", capture=False)

    started = datetime.now(UTC)
    failed, lines = [], []
    for name, spec in packages.items():
        try:
            now = current(name, spec)
            found = latest(spec, cutoff_for(spec, started))
            if found is None:
                lines.append(f"| {name} | {short(spec, now)} | nothing older than {WAIT_DAYS} days |")
                continue
            new, link = found
            if up_to_date(spec, now, new):
                lines.append(f"| {name} | {short(spec, now)} | up to date |")
                continue
            lines.append(f"| {name} | {short(spec, now)} | [{short(spec, new)}]({link}) |")
            if dry_run:
                continue
            if spec.get("bump") == "nix-update":
                if note := pull_request(name, spec, now, new, link, base):
                    print(f"{name}: {note}")
                    lines[-1] = f"| {name} | {short(spec, now)} | [{short(spec, new)}]({link}), {note} |"
            else:
                issue(name, spec, now, new, link)
        except Exception as e:  # One package's failure is reported, the rest go on.
            if isinstance(e, subprocess.CalledProcessError):
                # Its own output is in the log above, the report names the step.
                reason = e.stderr.strip().splitlines()[-1] if e.stderr else f"`{' '.join(e.cmd[:3])}` failed"
            else:
                reason = e
            failed.append(name)
            # A package found behind already has its row, the failure replaces it.
            if lines and lines[-1].startswith(f"| {name} |"):
                lines.pop()
            lines.append(f"| {name} | | failed: {reason} |")
            print(f"{name}: {reason}", file=sys.stderr)
            if not dry_run:
                run("git", "checkout", "-qf", base, capture=False, check=False)

    report = "\n".join(["| package | packaged | upstream |", "|---|---|---|", *lines])
    print(report)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a") as f:
            f.write(report + "\n")
    if failed:
        sys.exit(f"failed: {', '.join(failed)}")


if __name__ == "__main__":
    main()
