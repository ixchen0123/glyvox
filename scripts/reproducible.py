#!/usr/bin/env python3
"""Keep release output independent of the Mac that built it.

Three things tie a build to one machine: `__FILE__` in C and C++ sources, the
debug map the linker leaves in each binary, and dates written in local time.
release.py maps the first (`prefix_map_settings`), removes the second before
signing and keeps the dSYMs (`strip_debug_map`, `archive_symbols`), and runs the
Sparkle and DMG tools in UTC. `check` then fails a release that still contains a
build folder or a date with a UTC offset:

    python3 scripts/reproducible.py check <app, dmg, file or folder>...
    python3 scripts/reproducible.py check --source <checkout>
"""
import argparse
import os
from pathlib import Path
import plistlib
import re
import shlex
import struct
import subprocess
import sys
import tempfile
import zlib

# Binaries this project links itself, relative to the app, with their dSYM beside the
# built app. Everything else arrives already linked and stripped.
LINKED = {
    "Contents/MacOS/glyvox": "glyvox.app.dSYM",
    "Contents/Helpers/glyvox": "glyvox.dSYM",
    "Contents/Frameworks/GlyvoxCore.framework/Versions/A/GlyvoxCore": "GlyvoxCore.framework.dSYM",
}
# Home folders that name no particular Mac: GitHub's hosted runners built the
# vendored speech libraries, and every Mac has a Shared folder.
COMMON_HOMES = {"runner", "Shared"}
NAME = rb"[^/\x00-\x1f\"'`<>|*$(){}\\]{1,64}"
HOME = re.compile(rb"/Users/(" + NAME + rb")(?=/)")
VOLUME = re.compile(rb"/Volumes/(" + NAME + rb")(?=/)")
USER_TEMPORARY = re.compile(rb"/var/folders/[A-Za-z0-9_+]{2}/[A-Za-z0-9_+]+")
# ISO 8601, Exif and RFC 822 (RSS) dates that carry a UTC offset. Offsets are whole
# quarter hours up to 14:00; with a space, only a time with seconds counts, so a range
# such as 17:00-19:00 is not one.
OFFSET_DATE = re.compile(
    rb"(?:\d{4}-\d\d-\d\dT\d\d:\d\d(?::\d\d(?:\.\d+)?)?"
    rb"|\d{4}[-:]\d\d[-:]\d\d \d\d:\d\d:\d\d(?:\.\d+)? ?"
    rb"|\d{1,2} [A-Z][a-z]{2} \d{4} \d\d:\d\d(?::\d\d)? )"
    rb"([+-](?:0\d|1[0-4]):?(?:00|15|30|45))(?!\d)")
WIDE_ROOTS = [b"\0".join(bytes([c]) for c in root) for root in (b"/Users/", b"/Volumes/")]
MAC_EPOCH_TOLERANCE = 15 * 60


def command(*args):
    return subprocess.run([str(a) for a in args], check=True, capture_output=True).stdout.decode()


def prefix_map_settings(source, derived):
    """Build settings that shorten `__FILE__` in every C and C++ target, packages included.

    Only macros are mapped. `-ffile-prefix-map` also rewrites debug information, and
    dsymutil then cannot find the Clang modules it needs. Swift has no counterpart for
    `#filePath`; `check` reports one that reaches a binary."""
    maps = []
    for folder, name in ((source, "/src"), (derived, "/build")):
        for path in dict.fromkeys((str(folder), str(Path(folder).resolve()))):
            maps.append(shlex.quote(f"-fmacro-prefix-map={path}={name}"))
    swift = " ".join(f"-Xcc {flag}" for flag in maps)
    return [f"OTHER_CFLAGS=$(inherited) {' '.join(maps)}", f"OTHER_SWIFT_FLAGS=$(inherited) {swift}"]


def uuids(path):
    return sorted(re.findall(r"UUID: ([0-9A-F-]{36})", command("dwarfdump", "--uuid", path)))


def strip_debug_map(app):
    """Remove the linker's debug map: a list of source and object paths on this Mac.

    Function names stay in the symbol table, so crash reports read as before; line
    numbers come from the dSYM. Run it before signing, which it invalidates."""
    app = Path(app).resolve()
    for name, symbols in LINKED.items():
        binary = app / name
        before = uuids(binary)
        if not before or uuids(app.parent / symbols) != before:
            raise RuntimeError(f"No dSYM matches {name}; crash reports could not be symbolicated")
        command("xcrun", "strip", "-S", binary)
        if uuids(binary) != before:
            raise RuntimeError(f"Stripping changed the identity of {name}")


def archive_symbols(products, archive):
    """One zip of the dSYMs, kept beside the release and never published."""
    archive = Path(archive).resolve()
    archive.unlink(missing_ok=True)
    subprocess.run(["zip", "-q", "-r", "-X", archive, *LINKED.values()], cwd=products, check=True)


def local_zone():
    """This Mac's time zone name, or None for UTC."""
    try:
        name = os.readlink("/etc/localtime").partition("zoneinfo/")[2]
    except OSError:
        return None
    return name.encode() if "/" in name and not name.startswith("Etc/") else None


def problems(data, source=False, zone=None):
    """What ties these bytes to one Mac, as short descriptions without the values."""
    found = set()

    def inspect(text):
        if any(match.group(1).decode("latin-1") not in COMMON_HOMES for match in HOME.finditer(text)):
            found.add("a user's home folder")
        if source:  # Documentation and fixtures may name example volumes.
            return
        # The installer's background alias names its own volume.
        if any(not re.fullmatch(rb"Glyvox(?: \d+)?", match.group(1)) for match in VOLUME.finditer(text)):
            found.add("a folder on an external volume")
        if USER_TEMPORARY.search(text):
            found.add("a user's temporary folder")

    inspect(data)
    for root in WIDE_ROOTS:
        start = data.find(root)
        while start >= 0:
            inspect(data[start:start + 512][::2])
            start = data.find(root, start + 1)
    if any(match.group(1).replace(b":", b"")[1:] != b"0000" for match in OFFSET_DATE.finditer(data)):
        found.add("a date with a UTC offset")
    if zone and zone in data:
        found.add("this Mac's time zone")
    return sorted(found)


def volume_dates(archive):
    """Creation and last-check dates in the HFS+ header of a zlib-compressed DMG.

    HFS+ keeps the creation date in local time and the check date in UTC, both set
    when the volume is made, so any difference between them is the UTC offset."""
    with Path(archive).open("rb") as image:
        image.seek(-512, os.SEEK_END)
        trailer = image.read(512)
        if trailer[:4] != b"koly":
            raise RuntimeError(f"Not a disk image: {archive}")
        data_offset, = struct.unpack(">Q", trailer[24:32])
        xml_offset, xml_length = struct.unpack(">QQ", trailer[216:232])
        image.seek(xml_offset)
        for table in plistlib.loads(image.read(xml_length))["resource-fork"]["blkx"]:
            blocks, start = table["Data"], b""
            for index in range(struct.unpack(">I", blocks[200:204])[0]):
                kind, _, _, sectors, offset, length = struct.unpack(">IIQQQQ", blocks[204 + 40 * index:244 + 40 * index])
                image.seek(data_offset + offset)
                if kind == 0x80000005:
                    start += zlib.decompress(image.read(length))
                elif kind == 1:
                    start += image.read(length)
                elif kind in (0, 2):
                    start += bytes(min(sectors * 512, 4096))
                else:
                    break
                if len(start) >= 1536:
                    break
            header = start[1024:1536]
            if header[:2] in (b"H+", b"HX"):
                created, _, _, checked = struct.unpack(">4I", header[16:32])
                return created, checked
    raise RuntimeError(f"Cannot read the volume header of {archive}")


def files(root, source=False):
    """Every file and link below `root`; of the sources, only what the repository publishes."""
    root = Path(root)
    if root.is_file():
        yield root
    elif source and (root / ".git").exists():
        names = command("git", "-C", root, "ls-files", "-z").split("\0")
        yield from (root / name for name in sorted(names) if (root / name).is_file())
    else:
        for base, directories, names in os.walk(root):
            if source and "__pycache__" in directories:
                # Python writes these while a release runs its scripts; Git never publishes them.
                directories.remove("__pycache__")
            # A release links the native libraries into its exported sources.
            linked = [] if source else [name for name in directories if (Path(base) / name).is_symlink()]
            yield from (Path(base) / name for name in sorted(names + linked))


def check(path, source=False, zone=None):
    """Every problem in a file, folder, app or DMG as `name: problem`."""
    path = Path(path)
    if not path.exists():
        raise RuntimeError(f"Nothing to check at {path}")
    if path.suffix == ".dmg":
        created, checked = volume_dates(path)
        found = ([f"{path.name}: a volume date in local time"] if abs(created - checked) > MAC_EPOCH_TOLERANCE else [])
        with tempfile.TemporaryDirectory(prefix="glyvox-contents-") as mount:
            command("hdiutil", "attach", path, "-readonly", "-nobrowse", "-mountpoint", mount)
            try:
                return found + check(mount, zone=zone)
            finally:
                command("hdiutil", "detach", mount)
    found = []
    for file in files(path, source):
        name = file.name if file == path else str(file.relative_to(path))
        data = os.fsencode(os.readlink(file)) if file.is_symlink() and file != path else file.read_bytes()
        # Names are public too; the slash lets a trailing folder match.
        found += [f"{name}: {problem}" for problem in problems(data + b"\n" + os.fsencode(name) + b"/", source, zone)]
    return found


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    checking = commands.add_parser("check", help="Fail when output names a build folder or a local time")
    checking.add_argument("paths", nargs="+", type=Path)
    checking.add_argument("--source", action="store_true", help="Source files: example volume names are allowed")
    args = parser.parse_args()
    found = [problem for path in args.paths for problem in check(path, args.source, local_zone())]
    if found:
        print("\n".join(found), file=sys.stderr)
        raise SystemExit(f"error: {len(found)} place(s) depend on the Mac that built them; see docs/updates.md")
    print(f"PASS: {len(args.paths)} item(s) contain no build folder and only UTC dates", flush=True)


if __name__ == "__main__":
    main()
