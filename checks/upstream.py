"""The upstream check's tests, run by checks/upstream.nix. `gh`, nix-update and the registries are replaced, git is real:
each test that pushes has an origin of its own in a temporary directory."""

import importlib.util
import os
import subprocess
from datetime import UTC, datetime

import pytest

spec = importlib.util.spec_from_file_location("upstream", os.environ["UPSTREAM"])
upstream = importlib.util.module_from_spec(spec)
spec.loader.exec_module(upstream)

CUTOFF = datetime(2026, 1, 10, tzinfo=UTC)
OLD, NEW = "2026-01-01T00:00:00Z", "2026-01-11T00:00:00Z"
BRANCH = "upstream/pkg"


def git(cwd, *args):
    return subprocess.run(["git", *args], cwd=cwd, check=True, text=True, capture_output=True).stdout.strip()


def commit(cwd, text, name="Someone", email="someone@example.com", *args):
    (cwd / "pkg.nix").write_text(text)
    git(cwd, "-c", f"user.name={name}", "-c", f"user.email={email}", "commit", "-qam", text, *args)


@pytest.fixture
def repo(tmp_path, monkeypatch):
    """The workflow's checkout and a second clone for the person, `gh` calls recorded. Open PRs are in `prs`."""
    origin, checkout, person = tmp_path / "origin", tmp_path / "checkout", tmp_path / "person"
    git(tmp_path, "init", "-q", "--bare", "-b", "main", str(origin))
    git(tmp_path, "clone", "-q", str(origin), str(person))
    git(person, "checkout", "-q", "-b", "main")
    (person / "pkg.nix").write_text("1.0")
    git(person, "add", "pkg.nix")
    commit(person, "1.0.0")
    git(person, "push", "-q", "origin", "main")
    git(tmp_path, "clone", "-q", str(origin), str(checkout))
    git(checkout, "config", "user.name", upstream.BOT_NAME)
    git(checkout, "config", "user.email", upstream.BOT_EMAIL)
    monkeypatch.chdir(checkout)

    real_run = upstream.run
    prs, calls = [], []

    def run(*args, **kwargs):
        if args[0] == "gh":
            calls.append(args)
            return ""
        return real_run(*args, **kwargs)

    monkeypatch.setattr(upstream, "run", run)
    monkeypatch.setattr(upstream, "open_numbers", lambda *_: prs)
    monkeypatch.setattr(upstream, "nix_update", lambda *args: (checkout / "pkg.nix").write_text(args[1]))

    class Repo:
        pass

    r = Repo()
    r.origin, r.person, r.prs, r.calls = origin, person, prs, calls
    r.head = lambda: git(origin, "rev-parse", f"refs/heads/{BRANCH}")
    r.text = lambda: git(origin, "show", f"{BRANCH}:pkg.nix")
    r.bump = lambda new: upstream.pull_request("pkg", {"npm": "pkg"}, "1.0.0", new, "https://example.com", "main")
    return r


def opened(repo):
    """The first bump, with its pull request, and the branch checked out by the person."""
    assert repo.bump("1.1.0") is None
    repo.prs.append({"number": 5, "title": "pkg: 1.0.0 -> 1.1.0"})
    git(repo.person, "fetch", "-q")
    git(repo.person, "checkout", "-q", BRANCH)
    repo.calls.clear()


def test_own_branch_is_refreshed(repo):
    opened(repo)
    assert repo.text() == "1.1.0"
    assert repo.bump("1.2.0") is None
    assert repo.text() == "1.2.0"
    assert ("gh", "pr", "edit", "5") == repo.calls[0][:4]


def test_manual_commit_survives(repo):
    opened(repo)
    commit(repo.person, "repaired")
    git(repo.person, "push", "-q", "origin", BRANCH)
    before = repo.head()
    assert "#5" in repo.bump("1.2.0")
    assert repo.head() == before
    assert repo.calls == []


def test_amended_commit_survives(repo):
    opened(repo)
    commit(repo.person, "repaired", "Someone", "someone@example.com", "--amend")
    assert git(repo.person, "log", "-1", "--format=%ae") == upstream.BOT_EMAIL
    git(repo.person, "push", "-q", "--force", "origin", BRANCH)
    before = repo.head()
    assert "#5" in repo.bump("1.2.0")
    assert repo.head() == before


def test_manual_commit_without_pull_request_survives(repo):
    opened(repo)
    commit(repo.person, "repaired")
    git(repo.person, "push", "-q", "origin", BRANCH)
    repo.prs.clear()
    before = repo.head()
    assert "no open pull request" in repo.bump("1.2.0")
    assert repo.head() == before


def test_commit_pushed_during_the_bump_survives(repo, monkeypatch):
    opened(repo)

    def nix_update(*args):
        commit(repo.person, "repaired")
        git(repo.person, "push", "-q", "origin", BRANCH)
        with open("pkg.nix", "w") as f:
            f.write(args[1])

    monkeypatch.setattr(upstream, "nix_update", nix_update)
    with pytest.raises(subprocess.CalledProcessError):
        repo.bump("1.2.0")
    assert repo.text() == "repaired"


def test_pull_request_for_a_newer_version_stays(repo):
    opened(repo)
    before = repo.head()
    assert "newer" in repo.bump("1.0.5")
    assert repo.head() == before


def test_newest_waits():
    releases = [("1.9.0", OLD, "a"), ("1.10.0", OLD, "b"), ("1.11.0", NEW, "c"), ("2.0.0-rc.1", OLD, "d")]
    assert upstream.newest(releases, CUTOFF) == ("1.10.0", "b")
    assert upstream.newest([("1.0.0", NEW, "a")], CUTOFF) is None
    with pytest.raises(ValueError, match="no release"):
        upstream.newest([], CUTOFF)


def test_own_projects_do_not_wait():
    now = datetime(2026, 1, 17, tzinfo=UTC)
    assert upstream.cutoff_for({"github-branch": "Altirix/balance"}, now) == now
    assert upstream.cutoff_for({"github-release": "Altirix/switchboard"}, now) == now
    for theirs in ({"github-release": "o/Altirix"}, {"npm": "pkg"}, {"gitlab-branch": "Altirix/x"}):
        assert upstream.cutoff_for(theirs, now) == CUTOFF


def test_npm(monkeypatch):
    package = {
        "dist-tags": {"latest": "1.3.0"},
        "versions": {"1.0.0": {}, "1.1.0": {}, "1.2.0": {"deprecated": "broken"}, "1.3.0": {}, "2.0.0": {}},
        "time": {"1.0.0": OLD, "1.1.0": OLD, "1.2.0": OLD, "1.3.0": NEW, "2.0.0": OLD, "1.1.5": OLD},
    }
    monkeypatch.setattr(upstream, "fetch_json", lambda _: package)
    assert upstream.latest({"npm": "pkg"}, CUTOFF)[0] == "1.1.0"


def test_pypi(monkeypatch):
    def file(time, yanked=False):
        return {"upload_time_iso_8601": time, "yanked": yanked}

    releases = {"1.0": [file(OLD)], "1.1": [file(OLD, True)], "1.2": [file(OLD), file(NEW)], "1.3": []}
    monkeypatch.setattr(upstream, "fetch_json", lambda _: {"releases": releases})
    assert upstream.latest({"pypi": "pkg"}, CUTOFF)[0] == "1.0"


def test_github_releases(monkeypatch):
    def release(tag, time, **flags):
        return {"tag_name": tag, "published_at": time, "html_url": tag, "draft": False, "prerelease": False, **flags}

    releases = [
        release("v1.3", NEW),
        release("v1.2", OLD, prerelease=True),
        release("v1.1", None, draft=True),
        release("chart-9.0", OLD),
        release("v1.0", OLD),
    ]
    monkeypatch.setattr(upstream, "gh_api", lambda _: releases)
    assert upstream.latest({"github-release": "o/r", "tag-regex": "v(.+)"}, CUTOFF) == ("1.0", "v1.0")


def test_github_branch_skips_what_was_merged_since(monkeypatch):
    def entry(sha, time, *parents):
        return {"sha": sha, "commit": {"committer": {"date": time}}, "parents": [{"sha": p} for p in parents]}

    # `side` is old, but only reached the branch with the new merge.
    history = [entry("merge", NEW, "base", "side"), entry("side", "2026-01-05T00:00:00Z", "base"), entry("base", OLD)]
    monkeypatch.setattr(upstream, "gh_api", lambda _: history)
    assert upstream.github_branch_commit("o/r", "HEAD", CUTOFF) == "base"


def test_a_newer_package_is_up_to_date(monkeypatch):
    assert upstream.up_to_date({"npm": "pkg"}, "1.10.0", "1.9.0")
    assert not upstream.up_to_date({"npm": "pkg"}, "1.9.0", "1.10.0")
    times = {"aaa": NEW, "bbb": OLD}
    monkeypatch.setattr(upstream, "commit_time", lambda _, sha: datetime.fromisoformat(times[sha]))
    assert upstream.up_to_date({"github-branch": "o/r"}, "aaa", "bbb")
    assert not upstream.up_to_date({"github-branch": "o/r"}, "bbb", "aaa")
