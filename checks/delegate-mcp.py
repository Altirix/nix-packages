"""delegate-mcp's tests, run by checks/delegate-mcp.nix. The gateway is replaced by a list of scripted answers, so
each test can also look at what would have been sent."""

import asyncio
import importlib.util
import json
import os

import pytest

spec = importlib.util.spec_from_file_location("delegate_mcp", os.environ["DELEGATE_MCP"])
delegate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(delegate)

MARK = "do-not-send"


class Gateway:
    def __init__(self):
        self.answers, self.sent = [], []

    def say(self, content, finish="stop", calls=None):
        message = {"content": content}
        if calls:
            message["tool_calls"] = [{"id": str(i), "function": {"name": n, "arguments": json.dumps(a)}}
                                     for i, (n, a) in enumerate(calls)]
        self.answers.append({"choices": [{"message": message, "finish_reason": finish}]})

    async def __call__(self, method, path, payload=None):
        self.sent.append(json.dumps(payload))
        return self.answers.pop(0)


@pytest.fixture
def gateway(monkeypatch):
    fake = Gateway()
    monkeypatch.setattr(delegate, "gateway", fake)
    return fake


@pytest.fixture
def project(tmp_path, monkeypatch):
    for name in [n for n in os.environ if n.startswith("DELEGATE_") and n != "DELEGATE_MCP"]:
        monkeypatch.delenv(name)
    monkeypatch.setenv("DELEGATE_DEFAULT_MODEL", "a/model")
    monkeypatch.setenv("XDG_CACHE_HOME", str(tmp_path / "cache"))
    root = tmp_path / "project"
    root.mkdir()
    monkeypatch.chdir(root)
    return root


def write(root, path, text="text\n"):
    file = root / path
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_text(text)
    return file


def run(coroutine):
    return asyncio.run(coroutine)


# Names, for every part of a path


HELD = ["secrets/host.yaml", "secrets/deep/er/notes.txt", "a/Secrets/x.txt", "credentials/x.py", ".env.d/x", ".ssh/config",
        "secrets.yaml", ".env"]


@pytest.mark.parametrize("path", HELD)
def test_refused_names_hold_for_every_tool(project, gateway, path):
    write(project, path, MARK + "\n")
    write(project, "ok.txt")
    parent = os.path.dirname(path)
    write(project, "links/.keep")
    (project / "links/plain.txt").symlink_to(project / path)

    for given in (path, str(project / path), "links/plain.txt", f"links/../{path}"):
        with pytest.raises(delegate.DelegateError, match="refused"):
            run(delegate.ask("q", [given]))
        with pytest.raises(delegate.DelegateError, match="refused"):
            run(delegate.map_files("q", [given]))
    assert delegate.gather(["**/*", f"{parent or '.'}/*"])[0] == [("ok.txt", "text\n")]

    gateway.say(None, calls=[("read_file", {"path": path}), ("read_file", {"path": "links/plain.txt"}),
                             ("grep", {"pattern": MARK[:6]}), ("grep", {"pattern": MARK[:6], "path": path}),
                             ("list_dir", {"path": parent}), ("propose_edit", {"path": path, "old": MARK[:6], "new": "x"})])
    gateway.say("done")
    assert MARK not in run(delegate.agent("t", edits=True))
    assert MARK not in "".join(gateway.sent)


def test_a_directory_below_a_refused_one_is_not_listed_or_searched(project):
    write(project, "secrets/deep/a.txt", MARK)
    ws = delegate.Workspace()
    assert ws.list_dir("secrets/deep").startswith("error: refused")
    assert ws.grep(MARK, "secrets/deep").startswith("error: refused")


def test_index_results_follow_the_same_names(project):
    ws = delegate.Workspace()
    assert ws.from_index("- `secrets/a.py:3` x\n- `src/a.py:3` y") == "- `src/a.py:3` y"
    assert ws.from_index("**File**: `secrets/a.py`\nsource").startswith("error")


def test_a_named_root_is_the_owners_choice(project, monkeypatch):
    root = project / "secret-santa"
    write(root, "src/a.txt")
    write(root, "secrets/b.txt", MARK)
    monkeypatch.chdir(root)
    assert delegate.gather(["src/a.txt"])[0] == []
    monkeypatch.setenv("DELEGATE_ROOTS", str(root))
    assert delegate.gather(["src/a.txt", "secrets/b.txt"])[0] == [("src/a.txt", "text\n")]
    assert "src/" in delegate.Workspace().list_dir()


def test_ordinary_names_are_read(project):
    paths = ["src/keyboard.py", "src/environment/a.py", "docs/a.md", "hosts/llm/default.nix"]
    for path in paths:
        write(project, path)
    assert delegate.gather(paths) == ([(p, "text\n") for p in paths], [])


# Searches that leave something out


def test_a_search_cut_short_says_so(project, gateway, monkeypatch):
    monkeypatch.setattr(delegate, "MAX_WALK", 10)
    for i in range(8):
        write(project, f"d{i}/a.txt")
        write(project, f"d{i}/b.txt")
    write(project, "z/a.txt", "needle\n")
    ws = delegate.Workspace()
    assert "only part of the tree" in ws.grep("needle")
    assert "only part of the tree" in ws.grep("text")
    assert ws.grep("needle", "z") == "z/a.txt:1: needle"

    gateway.say(None, calls=[("grep", {"pattern": "needle"}), ("grep", {"pattern": "needle"})])
    gateway.say("not there")
    assert run(delegate.agent("t")).count("only part of the tree") == 1


def test_a_file_too_large_to_search_is_counted(project, monkeypatch):
    monkeypatch.setenv("DELEGATE_MAX_FILE_BYTES", "100")
    write(project, "big.txt", "needle\n" * 100)
    write(project, "small.txt")
    write(project, "image", "\0needle")
    write(project, ".env", "needle")
    for path in ("", "big.txt"):
        assert delegate.Workspace().grep("needle", path) == \
            "no match\n... 1 files or directories were not searched, too large or unreadable"


def test_a_whole_search_has_no_warning(project):
    write(project, "a.txt")
    ws = delegate.Workspace()
    assert ws.grep("nothing") == "no match"
    assert ws.notes == []


# Names with brackets


@pytest.mark.parametrize("path", ["app/[id]/page.tsx", "app/[[...slug]]/page.tsx", "app/[id].tsx", "what?.txt"])
def test_a_name_with_glob_characters(project, path):
    write(project, path)
    for given in (path, str(project / path)):
        assert delegate.gather([given]) == ([(path, "text\n")], [])


def test_brackets_beside_wildcards(project):
    write(project, "app/[id]/page.tsx")
    write(project, "src/a1.txt")
    write(project, "src/a2.txt")
    write(project, "src/a3.txt")
    for given in ("app/[id]/*.tsx", "**/[id]/page.tsx"):
        assert [f for f, _ in delegate.gather([given])[0]] == ["app/[id]/page.tsx"]
    assert [f for f, _ in delegate.gather(["src/a[12].txt"])[0]] == ["src/a1.txt", "src/a2.txt"]


def test_a_root_with_brackets(project, monkeypatch):
    root = project / "[site]"
    write(root, "src/a.txt")
    write(project, "s/src/a.txt", MARK)
    monkeypatch.chdir(root)
    for given in ("src/*.txt", "src/a.txt", str(root / "src/*.txt")):
        assert delegate.gather([given]) == ([("src/a.txt", "text\n")], [])
    assert delegate.gather([str(root / "src/none.txt")])[0] == []


def test_grep_and_citations_take_brackets(project):
    write(project, "app/[id]/[slug].tsx", "needle\n")
    path = "app/[id]/[slug].tsx"
    assert delegate.Workspace().grep("needle", "app/[id]", "[slug].tsx") == f"{path}:1: needle"
    assert "1 checked, all found" in delegate.check_citations(f"see {path}:1")
    assert f"{path}:9 (the file has 1 lines)" in delegate.check_citations(f"see {path}:9")
    write(project, "a.py")
    assert "1 checked, all found" in delegate.check_citations("see [a.py:1](a.py)")


# The answer cache


@pytest.mark.parametrize("finish", ["length", "content_filter", None])
def test_only_a_whole_answer_is_cached(project, gateway, finish):
    write(project, "a.txt")
    gateway.say("half", finish)
    gateway.say("whole")
    first = run(delegate.ask("q", ["a.txt"]))
    assert ("cut off" in first) == (finish is not None)
    for _ in range(2):
        again = run(delegate.ask("q", ["a.txt"]))
        assert "whole" in again and "cut off" not in again
    assert len(gateway.sent) == 2 and "1 cached" in again


def test_a_cut_answer_shows_in_map_files_and_agent(project, gateway):
    write(project, "a.txt")
    gateway.say("half", "length")
    assert "half\n(answer cut off" in run(delegate.map_files("q", ["a.txt"]))
    gateway.say("half", "length")
    assert "half\n(answer cut off" in run(delegate.agent("t"))
