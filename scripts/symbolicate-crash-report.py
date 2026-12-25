#!/usr/bin/env python3
"""Read Oriv's reviewed text format. Only locally supplied archives provide paths."""
import argparse
from collections import defaultdict
from pathlib import Path
import re
import subprocess
import sys

UUID = r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}"
ARCH = r"arm64e?|x86_64h?"
FRAME = re.compile(rf"#([0-9]{{1,3}}) ([A-Za-z][A-Za-z0-9_.+-]{{0,63}}) ({ARCH}) ({UUID}) "
                   r"\+(0x[0-9a-f]{1,8})(?: [A-Za-z0-9_.$+():\[\] -]{1,160})?")
SLICE = re.compile(rf"UUID: ({UUID}) \(({ARCH})\) .*")
SECTION = re.compile(r"Crashed thread|Last exception|Thread [0-9]{1,3}")


def parse(data):
    if len(data) > 256 * 1024:
        raise ValueError("Report is too large.")
    rows = []
    frames = defaultdict(list)
    for line in data.decode("utf-8").splitlines():
        if len(line) > 512:
            raise ValueError("Report line is too long.")
        if SECTION.fullmatch(line):
            rows.append(line)
        elif line.startswith("#"):
            match = FRAME.fullmatch(line)
            if not match:
                raise ValueError("Invalid frame.")
            number, binary, arch, uuid, offset = match.groups()
            frames[uuid.upper(), arch].append((len(rows), f"#{number} {binary}", offset))
            rows.append(line)
        if len(rows) > 650:
            raise ValueError("Too many frames.")
    if not frames:
        raise ValueError("No Oriv frames found.")
    return rows, frames


def dwarf_files(folders):
    for folder in folders:
        root = folder.resolve(strict=True)
        if not root.is_dir() or root.suffix not in {".dSYM", ".xcarchive"}:
            raise ValueError("Expected a .dSYM or .xcarchive folder.")
        bundles = [root] if root.suffix == ".dSYM" else root.glob("dSYMs/*.dSYM")
        for bundle in bundles:
            for file in (bundle / "Contents/Resources/DWARF").glob("*"):
                if file.is_file() and file.resolve().is_relative_to(root):
                    yield str(file)


def run(args):
    return subprocess.run(["/usr/bin/xcrun", *args], check=True, text=True, stdout=subprocess.PIPE,
                          timeout=60, stdin=subprocess.DEVNULL).stdout.splitlines()


def symbolicate(data, files, execute=run):
    rows, frames = parse(data)
    matched = 0
    for file in files:
        for line in execute(["dwarfdump", "--uuid", file]):
            match = SLICE.fullmatch(line)
            if not match:
                continue
            uuid, arch = match.groups()
            group = frames.pop((uuid.upper(), arch), [])
            if not group:
                continue
            symbols = execute(["atos", "-o", file, "-arch", arch, "-offset", *[f[2] for f in group]])
            if len(symbols) != len(group):
                raise ValueError("Unexpected number of frames from atos.")
            for (row, label, offset), symbol in zip(group, symbols):
                if symbol and not symbol.startswith("0x"):
                    rows[row] = f"{label} +{offset}  {symbol}"
                    matched += 1
        if not frames:
            break
    return rows, matched


def self_test():
    uuid = "01234567-89AB-4CDE-8FAB-0123456789AB"
    frame = f"#0 Oriv arm64 {uuid} +0x20"
    calls = []

    def fake(args):
        calls.append(args)
        if args[0] == "dwarfdump":
            return [f"UUID: {uuid} (arm64) file"]
        return ["example() (Example.swift:42)"]

    data = ("Crashed thread\n" + frame + "\n" + frame.replace("arm64", "x86_64")
            + "\n" + frame.replace("01234567", "99999999")).encode()
    rows, count = symbolicate(data, ["local file"], fake)
    assert count == 1 and rows[1].endswith("(Example.swift:42)") and rows[2:] == data.decode().splitlines()[2:]
    assert calls == [["dwarfdump", "--uuid", "local file"], ["atos", "-o", "local file", "-arch", "arm64", "-offset", "0x20"]]
    for bad in ["", frame + "; command", frame.replace("Oriv", "../../escape"),
                frame.replace("arm64", "-arch"), frame.replace(uuid, "invalid"), frame + "\x1b", frame + "0" * 8,
                (frame + "\n") * 651, "x" * 262145]:
        try:
            symbolicate(bad.encode(), ["local file"], fake)
        except ValueError:
            continue
        raise AssertionError("Invalid input accepted")
    assert len(calls) == 2
    print("Symbolication self-test passed.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("report", type=Path, nargs="?")
    parser.add_argument("archives", type=Path, nargs="*")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return
    if not args.report or not args.archives:
        parser.error("Provide a report and one or more .dSYM or .xcarchive folders.")
    try:
        if not args.report.is_file():
            raise ValueError("Expected a regular report file.")
        with args.report.open("rb") as source:
            rows, count = symbolicate(source.read(256 * 1024 + 1), dwarf_files(args.archives))
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        parser.error(str(exc))
    print("\n".join(rows))
    if not count:
        sys.exit("No frames resolved. Check the binary UUIDs and architectures against the release archive.")


if __name__ == "__main__":
    main()
