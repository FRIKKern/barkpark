#!/usr/bin/env python3
"""Pair the parity app's separate pull and raw get with one native block read.

Only installed on the parity runner's PATH. The app uses a private working
directory and one parent process per session. Never fetch proof on a save.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


def main(args):
    bp = os.environ["BARKDOWN_REAL_BP"]
    routing = []
    while args[:1] in (["-s"], ["-d"], ["-w"], ["-p"]):
        routing.extend(args[:2])
        args = args[2:]
    command = [bp, *routing, *args]
    read = (len(args) == 8 and args[:3] == ["doc", "get", "paper"]
            and args[4:] == ["--perspective", "raw", "-o", "json"])
    save = (len(args) == 8 and args[:2] == ["bulldocs", "patch"]
            and args[3:] == ["--file", "-", "--yes", "-o", "json"])
    # Barkdown #347 creates an empty private directory for each pull. Its
    # following doc get must see the exact blocks that supplied this anchor.
    directory = os.environ.get("BARKPARK_PAPER_DIR")
    pull = (directory and len(args) == 5 and args[:2] == ["paper", "pull"]
            and args[3:] == ["-o", "json"] and "-s" in routing)
    if not (read or save or pull):
        os.execv(bp, command)

    slug = args[3 if read else 2]
    if not re.fullmatch(r"(?:drafts\.)?[a-zA-Z0-9_-]+", slug):
        os.execv(bp, command)

    scope = json.dumps([os.getppid(), os.getcwd(), routing, slug]).encode()
    root = Path(os.environ["RUNNER_TEMP"]) / "parity-views" / hashlib.sha256(scope).hexdigest()
    root.mkdir(parents=True, exist_ok=True)
    pending = root / "document.json"

    def remember(rev, view):
        if type(rev) is int and isinstance(view, str) and re.fullmatch("[a-f0-9]{64}", view):
            (root / str(rev) / view).mkdir(parents=True, exist_ok=True)

    if read and pending.exists():
        # Consume once. Independent verification reads must reach the server.
        sys.stdout.buffer.write(pending.read_bytes())
        pending.unlink()
        return 0

    pending.unlink(missing_ok=True)
    if pull or read:
        result = subprocess.run([bp, *routing, "paper", "pull", slug, "--blocks", "-o", "json"],
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE)
        if result.returncode:
            if read:
                os.execv(bp, command)
            return result.returncode
        payload = json.loads(result.stdout)
        doc = payload["document"]
        view = payload["bpmlView"]
        if (doc["_id"] != slug or bool(doc.get("_draft")) != slug.startswith("drafts.")
                or str(doc["rev"]) != payload["rev"] or not isinstance(doc["blocks"], list)):
            return 1
        if pull:
            anchor = {"server": routing[routing.index("-s") + 1], "rev": payload["rev"], "view": view}
            with (Path(directory) / "state.json").open("x") as f:
                json.dump({"papers": {slug: anchor}}, f)
            with tempfile.NamedTemporaryFile(dir=root, delete=False) as tmp:
                tmp.write(json.dumps(doc).encode())
            os.replace(tmp.name, pending)
            sys.stdout.buffer.write(result.stdout)
        else:
            # The standalone row helpers still use doc get followed by patch.
            remember(doc["rev"], view)
            sys.stdout.buffer.write(json.dumps(doc).encode())
        return 0

    data = sys.stdin.buffer.read()
    batch = json.loads(data)
    rev = batch.get("ifRev")
    if type(rev) is int and set(batch) == {"ifRev", "ops"}:
        # Never replace explicit proof or guess between same-revision reads.
        proofs = list((root / str(rev)).glob("*"))
        if len(proofs) == 1:
            batch["bpmlView"] = proofs[0].name
            data = json.dumps(batch).encode()

    result = subprocess.run(command, input=data, stdout=subprocess.PIPE)
    if result.returncode == 0:
        receipt = json.loads(result.stdout)
        remember(receipt.get("rev"), receipt.get("bpmlView"))
    sys.stdout.buffer.write(result.stdout)
    return result.returncode


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
