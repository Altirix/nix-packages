"""A RouterOS `/export` file over MCP, read-only: the menus, one menu's commands, a search, the whole text.

`routeros-export-mcp <export.rsc> [--hide MENU]...` answers over stdio. The file is read again on every call, so
whatever replaces it shows at once. The server only reads that one file: it has no connection to the router and no
credential. `--hide` leaves a menu (and the menus below it) out of every answer.
"""

import argparse
import re
import time
from pathlib import Path

from mcp.server.mcpserver import MCPServer
from mcp.server.mcpserver.exceptions import ToolError

# An export wraps long commands: a line ending in a backslash goes on in the next, indented by four spaces.
CONTINUATION = re.compile(r"\\\r?\n {4}")


def parse(text):
    """The export as (header comments, [(menu, [command, ...])]), in the file's order."""
    header, menus = [], []
    for line in CONTINUATION.sub("", text).replace("\r\n", "\n").split("\n"):
        if line.startswith("/"):
            menus.append((line.strip(), []))
        elif not line.strip():
            continue
        elif menus:
            menus[-1][1].append(line)
        elif line.startswith("#"):
            header.append(line)
    return header, menus


def hidden(menu, hide):
    return any(menu == h or menu.startswith(h + " ") for h in hide)


class Export:
    def __init__(self, path, hide):
        self.path = Path(path)
        self.hide = [" ".join(h.split()) for h in hide]

    def read(self):
        """(header, visible menus, seconds since the file changed). Raises with what to tell the caller."""
        try:
            text = self.path.read_text(encoding="utf-8", errors="replace")
            age = time.time() - self.path.stat().st_mtime
        except OSError as error:
            raise ToolError(f"There is no export to read yet ({error.strerror}).") from error
        header, menus = parse(text)
        return header, [(m, c) for m, c in menus if not hidden(m, self.hide)], age

    def render(self, menus):
        return "\n".join(line for menu, commands in menus for line in [menu, *commands])


def serve(export):
    mcp = MCPServer("routeros-export", instructions=(
        "A copy of a RouterOS router's configuration export, read-only. It is not the live router: export_info "
        "says how old the copy is. Nothing here can change the router."
    ))

    @mcp.tool()
    def export_info() -> dict:
        """What the export is: the router's own header (RouterOS version, when it was written), how old the file
        is, and every menu with the number of commands in it. Start here. The export is a copy, not the live router."""
        header, menus, age = export.read()
        counts = {}
        for menu, commands in menus:
            counts[menu] = counts.get(menu, 0) + len(commands)
        return {
            "header": header,
            "age_hours": round(age / 3600, 1),
            "menus": counts,
            "hidden_menus": export.hide,
        }

    @mcp.tool()
    def export_menu(menu: str) -> str:
        """The commands of one menu, one per line and in the router's order, e.g. "/ip firewall filter". With
        `menu` "/ip firewall" it gives every menu below it too. Order matters for firewall rules."""
        wanted = " ".join(menu.split())
        _, menus, _ = export.read()
        found = [(m, c) for m, c in menus if m == wanted or m.startswith(wanted + " ")]
        if not found:
            raise ToolError(f"The export has no menu {wanted!r}. export_info lists the menus.")
        return export.render(found)

    @mcp.tool()
    def export_search(pattern: str, menu: str = "") -> list[dict]:
        """Commands that match a regular expression (case-insensitive), each with its menu, e.g. "10\\.100\\.1\\.11"
        or "comment=\\"labs: ". `menu` limits the search to one menu and the menus below it."""
        try:
            regex = re.compile(pattern, re.IGNORECASE)
        except re.error as error:
            raise ToolError(f"Not a regular expression: {error}") from error
        wanted = " ".join(menu.split())
        _, menus, _ = export.read()
        return [
            {"menu": m, "command": command}
            for m, commands in menus
            if not wanted or m == wanted or m.startswith(wanted + " ")
            for command in commands
            if regex.search(command)
        ]

    @mcp.tool()
    def export_full() -> str:
        """The whole export, wrapped lines joined. It is long: use export_menu or export_search for one question."""
        header, menus, _ = export.read()
        return "\n".join([*header, export.render(menus)])

    mcp.run()


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[1])
    parser.add_argument("export", help="the export file, read again on every call")
    parser.add_argument("--hide", action="append", default=[], metavar="MENU", help='a menu to leave out, e.g. "/ip firewall address-list"')
    args = parser.parse_args()
    serve(Export(args.export, args.hide))


if __name__ == "__main__":
    main()
