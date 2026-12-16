"""Admit ARCompact (arc) as a binary architecture family in REA's compiled bundles.

REA only takes the CPU families it lists, and refuses everything else while reading the header, before any
provider. This adds `arc` beside them, the way xtensa is wired in: ELF e_machine 93 (EM_ARC_COMPACT, ARC600/700)
is detected, and raw binaries can select it. Ghidra is the one provider that takes it (ghidra.nix has the
ARCompact module, whose ELF opinion picks ARCompact:LE:32:default); Hopper, IDA and Kuna decline it. ARCv2
(e_machine 195) stays unsupported, Ghidra has no language for it.

Every edit matches the bundle by content, not its hashed file names, and must match exactly as many times as
expected in each tree, or the build fails: a release that moves things needs this looked at again.

Usage: rea-arc.py <package>/dist   (dist/mcp, what `rea mcp` loads, dist/cli-runtime, the one-shot CLI, and
dist/mcp-catalog.json, the recorded catalog `rea mcp` lists its tools from)
"""

import hashlib
import json
import pathlib
import re
import sys

EDITS = [
    # ELF header detection.
    ("elf e_machine",
     r'(case 94: return "xtensa";)',
     r'\1 case 93: return "arc";', 1),
    # The families, which every architecture schema is built from.
    ("families",
     r'(BINARY_ARCHITECTURES = \[[^\]]*"hexagon",\s*"xtensa")(,\s*"8051"\s*\])',
     r'\1, "arc"\2', 1),
    # ELF only: kept out of the Mach-O and PE target schemas. Since 7.1.0 xtensa is excluded through
    # ELF_METADATA_ARCHITECTURES (it has .xtensa.info parsing), so arc goes in the list itself, before its end.
    ("header exclusions",
     r'(HEADER_ARCHITECTURE_EXCLUSIONS = \[[^\]]*"arm64_32")(\s*\])',
     r'\1, "arc"\2', 1),
    # Providers: Ghidra takes it, Hopper and Kuna (null) and IDA decline it.
    ("ghidra lane", r'(\bxtensa: true\b)', r'\1, arc: true', 1),
    ("hopper and kuna", r'(\bxtensa: null\b)', r'\1, arc: null', 2),
    ("ida", r'(\bxtensa: "unsupported")', r'\1, arc: "unsupported"', 1),
    # Raw binaries: selectable, 32-bit, 2-byte aligned entry (ARCompact mixes 16- and 32-bit instructions).
    ("raw families",
     r'(BINARY_ARCHITECTURES = \[\s*"x86",\s*"x86_64",\s*"arm",\s*"arm64",\s*"6502",\s*"m68k",\s*"8051")(\s*\])',
     r'\1, "arc"\2', 1),
    ("raw address width",
     r'(architecture === "x86" \|\| architecture === "arm" \|\| architecture === "m68k")( \? 4294967295n)',
     r'\1 || architecture === "arc"\2', 1),
    ("raw alignment",
     r'if \(architecture\.data === "m68k" && entry\.value % 2n !== 0n\) return selectionRejected\(`raw-binary m68k entry_point',
     'if ((architecture.data === "m68k" || architecture.data === "arc") && entry.value % 2n !== 0n) '
     'return selectionRejected(`raw-binary ${architecture.data} entry_point', 1),
    # The refusal text lists the raw families itself (Intl.ListFormat over the list above).
    ("raw ghidra language",
     r'(switch \(architecture\) \{)(\s*case "6502": return \{\s*languageId: "6502:LE:16:default")',
     r'\1 case "arc": return { languageId: "ARCompact:LE:32:default", compilerSpecId: "default", '
     r'defaultAddressSpace: "ram" };\2', 1),
]


def patch(tree):
    files = {p: p.read_text() for p in sorted(pathlib.Path(tree).glob("*.js"))}
    failed = []
    for name, pattern, replacement, expected in EDITS:
        regex = re.compile(pattern)
        found = sum(len(regex.findall(text)) for text in files.values())
        if found != expected:
            failed.append(f"{tree}: {name}: {found} matches, expected {expected}")
            continue
        for path, text in files.items():
            files[path] = regex.sub(replacement, text)
    if failed:
        sys.exit("rea-arc: " + "\n".join(failed))
    for path, text in files.items():
        if path.read_text() != text:
            path.write_text(text)


RAW_FAMILIES = {"x86", "x86_64", "arm", "arm64", "6502", "m68k", "8051"}


def patch_catalog(dist):
    """The recorded catalog, what tools/list answers from: its architecture enums, and its sha256 everywhere REA
    checks it. Its per-tool digests are left as recorded, they only identify the catalog."""
    catalog = dist / "mcp-catalog.json"
    raw = catalog.read_bytes()
    old = hashlib.sha256(raw).hexdigest()
    counts = {"families": 0, "raw families": 0}

    def enum(match):
        values = json.loads("[" + match.group(1) + "]")
        if "xtensa" in values and "x86_64" in values:
            counts["families"] += 1
        elif set(values) == RAW_FAMILIES:
            counts["raw families"] += 1
        else:
            return match.group(0)
        return '"enum":' + json.dumps(values + ["arc"], separators=(",", ":"))

    text = re.sub(r'"enum":\[([^\[\]]*)\]', enum, raw.decode())
    if not all(counts.values()):
        sys.exit(f"rea-arc: mcp-catalog.json: architecture enums not found: {counts}")
    new = hashlib.sha256(text.encode()).hexdigest()
    checks = [p for p in dist.rglob("*.js") if old in p.read_text()]
    if not any(p.parent.name == "mcp" for p in checks):
        sys.exit(f"rea-arc: the MCP server doesn't check mcp-catalog.json's sha256 {old} any more")
    catalog.write_text(text)
    for p in checks:
        p.write_text(p.read_text().replace(old, new))


dist = pathlib.Path(sys.argv[1])
for tree in ("mcp", "cli-runtime"):
    patch(dist / tree)
patch_catalog(dist)
