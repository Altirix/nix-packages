"""workbench-mcp's tests, run by checks/workbench-mcp.nix: each one a session with the program over stdio."""

import asyncio
import os
import re
import time

import pytest
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client


@pytest.fixture
def bench(tmp_path):
    """bench([(tool, arguments)]) gives each call's text, and whether it is an error."""
    (tmp_path / "work").mkdir()
    (tmp_path / "notes").write_text("Use agent-run.")

    def run(calls, after=None):
        async def session():
            server = StdioServerParameters(
                command="workbench-mcp", env=dict(os.environ),
                args=[str(tmp_path / "work"), "--jobs", str(tmp_path / "jobs"), "--instructions", str(tmp_path / "notes")])
            async with stdio_client(server) as (read, write), ClientSession(read, write) as client:
                started = await client.initialize()
                assert started.instructions.endswith("Use agent-run.")
                results = []
                for tool, arguments in calls:
                    answer = await client.call_tool(tool, arguments)
                    results.append(("\n".join(c.text for c in answer.content), answer.is_error))
                return results
        return asyncio.run(session())

    run.work = tmp_path / "work"
    return run


def alive(marker):
    return any(marker.encode() in open(f"/proc/{p}/cmdline", "rb").read()
               for p in os.listdir("/proc") if p.isdigit() and os.path.exists(f"/proc/{p}/cmdline"))


def test_files(bench):
    out = bench([
        ("file_write", {"path": "src/a.c", "content": "one\r\ntwo\r\ntwo\r\n"}),
        ("file_read", {"path": "src/a.c", "offset": 2, "limit": 1}),
        ("file_edit", {"path": "src/a.c", "old": "two", "new": "three"}),
        ("file_edit", {"path": "src/a.c", "old": "one\r\ntwo", "new": "1\r\n2"}),
        ("file_edit", {"path": "src/a.c", "old": "absent", "new": ""}),
        ("file_read", {"path": "gone"}),
    ])
    assert [err for _, err in out] == [False, False, True, False, True, True], out
    assert out[1][0] == "2\ttwo\n[lines 2 to 2 of 3]"
    assert "2 times" in out[2][0]
    # The line ends stay.
    assert (bench.work / "src/a.c").read_bytes() == b"1\r\n2\r\ntwo\r\n"


def test_a_binary_file_is_not_changed(bench):
    (bench.work / "image").write_bytes(b"\xff\x00abc")
    out = bench([("file_edit", {"path": "image", "old": "abc", "new": "x"})])
    assert out[0][1] and (bench.work / "image").read_bytes() == b"\xff\x00abc"


def test_search_and_list(bench):
    (bench.work / "a.c").write_text("int main;\n")
    (bench.work / "b.h").write_text("int other;\n")
    out = bench([
        ("file_search", {"pattern": "int \\w+;", "glob": "*.c"}),
        ("file_search", {"pattern": "absent"}),
        ("file_search", {"pattern": "("}),
        ("file_search", {"pattern": "--files"}),
        ("file_list", {}),
        ("file_list", {"limit": 1}),
    ])
    assert out[0][0] == "./a.c:1:int main;"
    assert out[1] == ("[nothing found]", False)
    assert out[2][1]
    assert out[3] == ("[nothing found]", False)
    assert out[4][0] == "./a.c\n./b.h"
    assert out[5][0] == "./a.c\n[1 more]"


def test_shell(bench):
    out = bench([
        ("shell_run", {"command": "pwd; echo err >&2; exit 3"}),
        ("shell_run", {"command": "sleep 4242 & echo left"}),
        ("shell_run", {"command": "echo before; sleep 4243", "timeout": 1}),
        ("shell_run", {"command": "yes | head -c 100000"}),
        ("shell_run", {"command": "true", "directory": "gone"}),
    ])
    assert out[0][0] == f"{bench.work}\nerr\n\n[exit code 3]"
    assert out[1][0] == "left\n\n[exit code 0]"
    assert "before" in out[2][0] and "stopped after 1 s" in out[2][0]
    assert "characters left out" in out[3][0] and len(out[3][0]) < 31000
    assert out[4][1]
    assert not alive("4242") and not alive("4243")


def test_jobs(bench):
    began = time.monotonic()
    out = bench([
        ("job_start", {"command": "echo first; sleep 2; echo last; exit 5"}),
        ("shell_run", {"command": "echo meanwhile"}),
        ("job_status", {"job": 1, "wait": 60}),
        ("job_start", {"command": "sleep 4244"}),
        ("job_status", {}),
        ("job_stop", {"job": 2}),
        ("job_status", {"job": 9}),
        ("job_start", {"command": "sleep 4245"}),
    ])
    assert out[0][0].startswith("job 1: running")
    assert out[1][0].startswith("meanwhile")
    assert "exit code 5" in out[2][0] and out[2][0].endswith("first\nlast\n")
    assert re.search(r"^job 1: exit code 5.*\njob 2: running", out[4][0])
    assert "killed by SIGTERM" in out[5][0]
    assert out[6][1]
    assert time.monotonic() - began < 40
    # The third one ended with the server.
    assert not alive("4244") and not alive("4245")
