#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Barkpark contributors
"""BarkUI's check for an app that serves the files as they are.

    python3 check.py                      this folder is BarkUI as built: every file
                                          in manifest.json, unchanged, and no other
    python3 check.py --app DIR_OR_FILE    also: the app keeps no BarkUI of its own

The app part fails on a line that sets a --bark-* or --ui-* name, an @font-face
for Geist, Geist Mono or Source Serif 4, a font file of those faces, a file named
as one of BarkUI's sheets or its glyph module, or a byte copy of any file in this
folder. Reading var(--bark-...) is fine. Exit 0 when
all is well, 1 with each problem named, 2 when the folder cannot be read.
Standard library only; Python 3.8 or newer.
"""
import argparse
import hashlib
import json
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
IGNORED = {".DS_Store", "__pycache__"}
APP_TEXT = {".css", ".html", ".htm", ".js", ".mjs", ".py", ".svg", ".ts"}
SETS_NAME = re.compile(r"(?<![\w-])--(?:bark|ui)-[\w-]+\s*:")
OWN_FACE = re.compile(r"@font-face\s*\{[^}]*font-family\s*:\s*[\"']?(Geist|Geist Mono|Source Serif 4)[\"']?", re.I)
FACE_FILE = re.compile(r"^(Geist|GeistMono|SourceSerif4).*\.(woff2?|ttf|otf)$", re.I)
OWN_NAMES = {"tokens.css", "barkui.css", "barkui-tools.css", "glyphs.css", "glyphs.mjs"}


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def walk(root):
    for path in sorted(root.rglob("*")) if root.is_dir() else [root]:
        if path.is_file() and not IGNORED.intersection(path.parts):
            yield path


def check_folder(manifest):
    problems = []
    listed = manifest["files"]
    for name, entry in listed.items():
        path = HERE / name
        if not path.is_file():
            problems.append(f"{name}: missing")
        elif digest(path) != entry["sha256"]:
            problems.append(f"{name}: changed since BarkUI built it; take a fresh copy, never edit it")
    for path in walk(HERE):
        name = path.relative_to(HERE).as_posix()
        if name not in listed and name != "manifest.json":
            problems.append(f"{name}: not part of BarkUI {manifest['version']}; keep app files outside this folder")
    return problems


def check_app(roots, manifest):
    problems, seen = [], 0
    ours = {entry["sha256"]: name for name, entry in manifest["files"].items()}
    for root in roots:
        for path in walk(root):
            # HERE is absolute and real; --app may be relative or pass through a link, so compare real folders.
            # Only the folder is resolved: a file linked in from elsewhere is still the app's own and is checked.
            folder = path.parent.resolve()
            if folder == HERE or HERE in folder.parents:
                continue
            seen += 1
            where = path.as_posix()
            if FACE_FILE.match(path.name):
                problems.append(f"{where}: a font file of BarkUI's faces; load fonts/ from BarkUI")
            if path.name in OWN_NAMES:
                problems.append(f"{where}: an own copy of BarkUI's {path.name}; link the one in this folder")
            copy = ours.get(digest(path))
            if copy:
                problems.append(f"{where}: a copy of BarkUI's {copy}; link the one in this folder")
            if path.suffix.lower() not in APP_TEXT:
                continue
            text = path.read_text(encoding="utf-8", errors="replace")
            sets = [(n, line) for n, line in enumerate(text.splitlines(), 1) if SETS_NAME.search(line)]
            for number, line in sets[:3]:
                problems.append(f"{where}:{number}: sets a BarkUI name ({line.strip()[:80]}); pick a skin instead")
            if len(sets) > 3:
                problems.append(f"{where}: sets BarkUI names on {len(sets) - 3} more lines")
            for match in OWN_FACE.finditer(text):
                number = text.count("\n", 0, match.start()) + 1
                problems.append(f"{where}:{number}: declares BarkUI's face {match.group(1)}; fonts.css declares it")
    return problems, seen


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--app", action="append", default=[], type=Path, help="an app file or folder to check")
    args = parser.parse_args(argv)
    try:
        manifest = json.loads((HERE / "manifest.json").read_text(encoding="utf-8"))
        if not manifest.get("files"):
            raise ValueError("manifest.json lists no files")
    except (OSError, ValueError) as error:
        print(f"barkui check: cannot read {HERE / 'manifest.json'}: {error}", file=sys.stderr)
        return 2
    problems = check_folder(manifest)
    seen = 0
    for root in args.app:
        if not root.exists():
            problems.append(f"{root}: no such file or folder")
    if args.app:
        app_problems, seen = check_app([root for root in args.app if root.exists()], manifest)
        problems += app_problems
        if not seen and not problems:
            problems.append("--app named no file to check")
    for problem in problems:
        print(f"barkui check: {problem}", file=sys.stderr)
    if problems:
        return 1
    tail = f"; app: {seen} files, no BarkUI of their own" if args.app else ""
    print(f"barkui {manifest['version']}: {len(manifest['files'])} files as built{tail}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
