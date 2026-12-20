#!/usr/bin/env python3
"""Bridge the parity fixture's separate CLI reads and saves until Barkdown carries bpmlView.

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
    if not (read or save):
        os.execv(bp, command)

    slug = args[3 if read else 2]
    if not re.fullmatch(r"(?:drafts\.)?[a-zA-Z0-9_-]+", slug):
        os.execv(bp, command)

    # Distinct views of one revision are ambiguous. Keep both and forward
    # the request without inventing a proof in that case.
    scope = json.dumps([os.getppid(), os.getcwd(), routing, slug]).encode()
    root = Path(os.environ["RUNNER_TEMP"]) / "parity-views" / hashlib.sha256(scope).hexdigest()

    def remember(rev, view):
        if type(rev) is int and isinstance(view, str) and re.fullmatch("[a-f0-9]{64}", view):
            (root / str(rev) / view).mkdir(parents=True, exist_ok=True)

    data = None
    if save:
        data = sys.stdin.buffer.read()
        batch = json.loads(data)
        rev = batch.get("ifRev")
        if type(rev) is int and set(batch) == {"ifRev", "ops"}:
            proofs = list((root / str(rev)).glob("*"))
            if len(proofs) == 1:
                batch["bpmlView"] = proofs[0].name
                data = json.dumps(batch).encode()

    result = subprocess.run(command, input=data, stdout=subprocess.PIPE)
    if result.returncode == 0:
        doc = json.loads(result.stdout)
        if save:
            remember(doc.get("rev"), doc.get("bpmlView"))
        else:
            doc = doc.get("document", doc)
            if (doc.get("_id") == slug and bool(doc.get("_draft")) == slug.startswith("drafts.")
                    and isinstance(doc.get("blocks"), list)):
                # Keep the original routing flags. The CLI pulls the exact
                # draft with perspective=raw under the same workspace/project.
                with tempfile.TemporaryDirectory() as tmp:
                    pull = subprocess.run(
                        [bp, *routing, "paper", "pull", slug, "-o", "json"],
                        env=dict(os.environ, BARKPARK_PAPER_DIR=tmp),
                        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                    )
                    if pull.returncode == 0:
                        anchor = json.loads((Path(tmp) / "state.json").read_text())["papers"][slug]
                        if anchor["rev"] == str(doc.get("rev")):
                            remember(doc["rev"], anchor.get("view"))
    sys.stdout.buffer.write(result.stdout)
    return result.returncode


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
