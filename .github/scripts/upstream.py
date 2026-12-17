"""Checks every package in upstream.toml against its upstream (.github/workflows/upstream.yml).

A package with `bump = "nix-update"` that is behind gets a pull request on upstream/<package>, refreshed when upstream
moves again, and CI is started on it. Any other package that is behind gets an issue labelled `upstream`, retitled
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

SYSTEM = "x86_64-linux"
LABEL = "upstream"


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


def latest(spec):
    """The newest upstream version (or commit), and a link to it."""
    if "npm" in spec:
        name = spec["npm"]
        version = fetch_json(f"https://registry.npmjs.org/{name}/latest")["version"]
        return version, f"https://www.npmjs.com/package/{name}/v/{version}"
    if "pypi" in spec:
        name = spec["pypi"]
        version = fetch_json(f"https://pypi.org/pypi/{name}/json")["info"]["version"]
        return version, f"https://pypi.org/project/{name}/{version}/"
    if "github-release" in spec:
        repo = spec["github-release"]
        release = gh_api(f"repos/{repo}/releases/latest")
        match = re.fullmatch(spec.get("tag-regex", "(.+)"), release["tag_name"])
        if not match:
            raise ValueError(f"tag {release['tag_name']} doesn't match {spec.get('tag-regex')}")
        return match.group(1), release["html_url"]
    if "github-branch" in spec:
        repo = spec["github-branch"]
        sha = gh_api(f"repos/{repo}/commits/{spec.get('branch', 'HEAD')}")["sha"]
        return sha, f"https://github.com/{repo}/commit/{sha}"
    if "gitlab-branch" in spec:
        path = spec["gitlab-branch"]
        project = urllib.parse.quote(path, safe="")
        sha = fetch_json(f"https://gitlab.com/api/v4/projects/{project}/repository/branches/{spec['branch']}")["commit"]["id"]
        return sha, f"https://gitlab.com/{path}/-/commit/{sha}"
    raise ValueError("no upstream source")


def is_commit(spec):
    return "github-branch" in spec or "gitlab-branch" in spec


def short(spec, version):
    return version[:10] if is_commit(spec) else version


def up_to_date(spec, now, new):
    # A packaged commit may be a prefix (kicad-master's version is its first 10 characters).
    return new.startswith(now) if is_commit(spec) else now == new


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


def pull_request(name, spec, now, new, link, base):
    """Opens or refreshes the pull request bumping `name` to `new`, on its own branch off `base`."""
    title = f"{name}: {short(spec, now)} -> {short(spec, new)}"
    branch = f"upstream/{name}"
    existing = open_numbers("pr", "--head", branch)
    if any(pr["title"] == title for pr in existing):
        print(f"{name}: pull request already open for {short(spec, new)}")
        return
    run("git", "checkout", "-B", branch, f"origin/{base}", capture=False)
    nix_update("--version", new, name)
    if "lockfile" in spec:
        move_lockfile(name, spec["lockfile"], now, new)
        # The npm dependencies again, from the release's lockfile.
        nix_update("--version", "skip", name)
    run("git", "commit", "-qam", title, capture=False)
    run("git", "push", "--force", "origin", f"HEAD:refs/heads/{branch}", capture=False)
    body = f"Upstream: {link}\n\nOpened by `.github/workflows/upstream.yml`. CI builds it; a patch that no longer applies fails there."
    if existing:
        run("gh", "pr", "edit", str(existing[0]["number"]), "--title", title, "--body", body, capture=False)
    else:
        run("gh", "pr", "create", "--head", branch, "--base", base, "--title", title, "--body", body, capture=False)
    run("gh", "workflow", "run", "release.yml", "--ref", branch, capture=False)
    run("git", "checkout", "-q", base, capture=False)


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
        run("git", "config", "user.name", "github-actions[bot]", capture=False)
        run("git", "config", "user.email", "41898282+github-actions[bot]@users.noreply.github.com", capture=False)
        run("gh", "label", "create", LABEL, "--force", "--color", "c5def5",
            "--description", "a newer upstream version", capture=False)

    failed, lines = [], []
    for name, spec in packages.items():
        try:
            now = current(name, spec)
            new, link = latest(spec)
            if up_to_date(spec, now, new):
                lines.append(f"| {name} | {short(spec, now)} | up to date |")
                continue
            lines.append(f"| {name} | {short(spec, now)} | [{short(spec, new)}]({link}) |")
            if dry_run:
                continue
            if spec.get("bump") == "nix-update":
                pull_request(name, spec, now, new, link, base)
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
