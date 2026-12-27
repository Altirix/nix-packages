"""Files, a shell and background jobs of one checkout over MCP, for a coding agent that runs somewhere else.

`workbench-mcp <root> [--jobs DIR] [--instructions FILE]` answers over stdio. A call that takes too long is cut off by
clients and proxies, so shell_run is short, and a long command is a job: started in one call, watched in others. A
job's output goes to a file in DIR, and the job ends with the server.
"""

import argparse
import asyncio
import contextlib
import os
import signal
import tempfile
import time
from pathlib import Path

from mcp.server.mcpserver import MCPServer
from mcp.server.mcpserver.exceptions import ToolError

# Clients give up on a call after a few minutes.
MAX_WAIT = 200
MAX_OUTPUT = 30_000
MAX_LINE = 2_000
STOP_GRACE = 5


def shorten(text, limit=MAX_OUTPUT):
    """The start and the end of a long text: the first error and the summary are there."""
    if len(text) <= limit:
        return text
    half = limit // 2
    return f"{text[:half]}\n[... {len(text) - 2 * half} characters left out ...]\n{text[-half:]}"


def tail(path, limit):
    """The last `limit` bytes of a file, from the start of a line."""
    with open(path, "rb") as file:
        size = file.seek(0, os.SEEK_END)
        file.seek(max(0, size - limit))
        data = file.read()
    if size > limit:
        data = data[data.find(b"\n") + 1:]
    return data.decode(errors="replace")


def result(code):
    return f"killed by {signal.Signals(-code).name}" if code < 0 else f"exit code {code}"


def signal_group(process, sig):
    with contextlib.suppress(ProcessLookupError):
        os.killpg(process.pid, sig)


async def end(process):
    """Stop a command with everything it started: TERM, then KILL."""
    signal_group(process, signal.SIGTERM)
    with contextlib.suppress(TimeoutError):
        await asyncio.wait_for(process.wait(), STOP_GRACE)
    signal_group(process, signal.SIGKILL)
    await process.wait()


class Workbench:
    def __init__(self, root, jobs):
        self.root = Path(root).resolve()
        self.jobs_dir = Path(jobs).absolute()
        self.jobs = {}

    def path(self, name):
        return self.root / name

    def file(self, name):
        path = self.path(name)
        if not path.is_file():
            raise ToolError(f"There is no file {name}.")
        return path

    def text(self, name):
        try:
            # newline="": a file keeps its line ends.
            with open(self.file(name), encoding="utf-8", newline="") as file:
                return file.read()
        except UnicodeDecodeError as error:
            raise ToolError(f"{name} is not a UTF-8 text file. Use shell_run to look at it or change it.") from error

    def write(self, name, text):
        path = self.path(name)
        try:
            path.parent.mkdir(parents=True, exist_ok=True)
            with open(path, "w", encoding="utf-8", newline="") as file:
                file.write(text)
        except OSError as error:
            raise ToolError(f"Can't write {name}: {error.strerror}.") from error

    async def start(self, command, directory, output):
        cwd = self.path(directory)
        if not cwd.is_dir():
            raise ToolError(f"There is no directory {directory}.")
        # Its own process group, so that stopping it takes along what it started.
        return await asyncio.create_subprocess_exec(
            "bash", "-c", command, cwd=cwd, stdin=asyncio.subprocess.DEVNULL, stdout=output, stderr=output,
            start_new_session=True)

    async def shell(self, command, timeout, directory):
        # A file, not a pipe: a process left in the background would hold a pipe open.
        with tempfile.TemporaryFile() as output:
            process = await self.start(command, directory, output)
            try:
                await asyncio.wait_for(process.wait(), timeout)
                status = result(process.returncode)
            except TimeoutError:
                status = f"stopped after {timeout} s: use job_start for a longer command"
            finally:
                await end(process)
            output.seek(0)
            return f"{shorten(output.read().decode(errors='replace'))}\n[{status}]"

    async def job_start(self, command, directory):
        number = max(self.jobs, default=0) + 1
        self.jobs_dir.mkdir(parents=True, exist_ok=True)
        log = self.jobs_dir / f"{number}.log"
        with open(log, "wb") as output:
            process = await self.start(command, directory, output)
        self.jobs[number] = {"process": process, "command": command, "log": log, "started": time.monotonic(), "ended": None}
        self.jobs[number]["watch"] = asyncio.create_task(self.watch(number))
        return number

    async def watch(self, number):
        job = self.jobs[number]
        await job["process"].wait()
        job["ended"] = time.monotonic()
        signal_group(job["process"], signal.SIGKILL)

    def job(self, number):
        if number not in self.jobs:
            raise ToolError(f"There is no job {number}. Jobs end with the server, their logs stay in {self.jobs_dir}.")
        return self.jobs[number]

    def job_line(self, number):
        job = self.job(number)
        code = job["process"].returncode
        state = "running" if code is None else result(code)
        seconds = (job["ended"] or time.monotonic()) - job["started"]
        return f"job {number}: {state}, {seconds:.0f} s, log {job['log']}: {job['command'][:200]}"

    async def stop_all(self):
        await asyncio.gather(*(end(j["process"]) for j in self.jobs.values() if j["process"].returncode is None))


def serve(bench, instructions):
    @contextlib.asynccontextmanager
    async def lifespan(_):
        try:
            yield
        finally:
            await bench.stop_all()

    mcp = MCPServer("workbench", instructions=instructions, lifespan=lifespan)

    @mcp.tool()
    def file_read(path: str, offset: int = 1, limit: int = 2000) -> str:
        """Lines of a text file, each with its number. `path` is relative to the checkout. `offset` is the first line."""
        lines = bench.text(path).splitlines()
        first = max(offset, 1)
        shown = [f"{n}\t{line[:MAX_LINE]}" for n, line in enumerate(lines[first - 1:first - 1 + max(limit, 1)], first)]
        last = first + len(shown) - 1
        note = f"\n[lines {first} to {last} of {len(lines)}]" if shown and len(shown) < len(lines) else ""
        return "\n".join(shown) + note if shown else f"[{len(lines)} lines, none from line {first}]"

    @mcp.tool()
    def file_write(path: str, content: str) -> str:
        """Write a whole text file, a new one or over the old one. For a change in a file use file_edit."""
        bench.write(path, content)
        return f"wrote {path}, {len(content.splitlines())} lines"

    @mcp.tool()
    def file_edit(path: str, old: str, new: str, replace_all: bool = False) -> str:
        """Replace `old` by `new` in a text file. `old` is the exact text, without line numbers, and occurs once unless
        `replace_all` is set."""
        text = bench.text(path)
        count = text.count(old) if old else 0
        if count == 0:
            raise ToolError(f"{path} does not hold that text. Read the file again.")
        if count > 1 and not replace_all:
            raise ToolError(f"{path} holds that text {count} times. Give more of the lines around it, or set replace_all.")
        bench.write(path, text.replace(old, new))
        return f"replaced {count} in {path}"

    async def ripgrep(arguments, limit):
        process = await asyncio.create_subprocess_exec(
            os.environ.get("WORKBENCH_RG", "rg"), "--no-config", *arguments, cwd=bench.root,
            stdin=asyncio.subprocess.DEVNULL, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
        out, err = await process.communicate()
        # 1 is no match. 2 can come with matches, from one file that it can't read.
        if process.returncode > 1 and not out:
            raise ToolError(err.decode(errors="replace").strip() or "the search failed")
        lines = [line[:MAX_LINE] for line in out.decode(errors="replace").splitlines()]
        more = f"\n[{len(lines) - limit} more]" if len(lines) > limit else ""
        return shorten("\n".join(lines[:limit]) + more) if lines else "[nothing found]"

    @mcp.tool()
    async def file_list(path: str = ".", glob: str = "", limit: int = 500) -> str:
        """The files under a directory, without those that .gitignore names. `glob` limits them, such as "*.c"."""
        return await ripgrep(["--files", "--hidden", "--sort=path", *(["--glob", glob] if glob else []), "--", path], limit)

    @mcp.tool()
    async def file_search(pattern: str, path: str = ".", glob: str = "", context: int = 0, limit: int = 200) -> str:
        """Lines that match a regular expression, with file and line number, without the files that .gitignore names.
        `glob` limits the files, such as "*.c". `context` adds lines around each match."""
        return await ripgrep(["--line-number", "--no-heading", "--with-filename", "--hidden", "--sort=path",
                              f"--context={max(context, 0)}", *(["--glob", glob] if glob else []), "--regexp", pattern, "--", path], limit)

    @mcp.tool()
    async def shell_run(command: str, timeout: int = 120, directory: str = ".") -> str:
        """Run a bash command in the checkout and give its output, at most 200 seconds. What it leaves in the background
        is stopped. For anything longer use job_start."""
        return await bench.shell(command, min(max(timeout, 1), MAX_WAIT), directory)

    @mcp.tool()
    async def job_start(command: str, directory: str = ".") -> str:
        """Start a bash command that takes long, such as a build, a test suite or a simulation, and return at once with
        its number. job_status says how it goes."""
        return bench.job_line(await bench.job_start(command, directory))

    @mcp.tool()
    async def job_status(job: int = 0, wait: int = 0, output: int = 4000) -> str:
        """How a job goes, with the last `output` characters of its log. `wait` waits up to 200 seconds for its end.
        Without `job`: every job, without the logs."""
        if not job:
            return "\n".join(bench.job_line(n) for n in bench.jobs) or "[no jobs]"
        process = bench.job(job)["process"]
        if wait > 0:
            with contextlib.suppress(TimeoutError):
                await asyncio.wait_for(process.wait(), min(wait, MAX_WAIT))
        return f"{bench.job_line(job)}\n{tail(bench.job(job)['log'], min(max(output, 0), MAX_OUTPUT))}"

    @mcp.tool()
    async def job_stop(job: int) -> str:
        """Stop a job with everything it started."""
        process = bench.job(job)["process"]
        if process.returncode is None:
            await end(process)
        return bench.job_line(job)

    mcp.run()


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[1])
    parser.add_argument("root", help="the checkout: relative paths start here, and commands run here")
    parser.add_argument("--jobs", type=Path, help="directory for the jobs' logs, by default a new one in the temporary directory")
    parser.add_argument("--instructions", type=Path, help="a file with more for the agent to know, such as how to run heavy jobs")
    args = parser.parse_args()
    instructions = ("The files, a shell and background jobs of a checkout on another machine. Paths are relative to the checkout. "
                    "A command that takes more than three minutes is a job: job_start, then job_status with `wait`.")
    if args.instructions:
        instructions += "\n\n" + args.instructions.read_text(encoding="utf-8")
    serve(Workbench(args.root, args.jobs or tempfile.mkdtemp(prefix="jobs-")), instructions)


if __name__ == "__main__":
    main()
