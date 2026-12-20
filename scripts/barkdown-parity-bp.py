#!/usr/bin/env python3
"""Pair the parity app's separate pull and raw get with one native block read.

Only installed on the parity runner's PATH. The app uses a private working
directory and one parent process per session. Never fetch proof on an editor save.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


def publish_fixture(bp, routing, command, slug):
    # The gaps and paper rows share this scratch slug. Only the row 9 setup
    # resets it. Never acquire proof for an editor save or retry a refusal.
    data = sys.stdin.buffer.read()
    body = json.loads(data)
    if (body.get("slug") != slug or body.get("title") != "Fenced ops round trip"
            or {"ifRev", "bpmlView"}.intersection(body)):
        return subprocess.run(command, input=data).returncode

    # The preceding row can leave rich blocks that BPML cannot print.
    read = subprocess.run([bp, *routing, "paper", "pull", slug, "--blocks", "-o", "json"],
                          stdin=subprocess.DEVNULL, capture_output=True)
    if read.returncode:
        if b": not_found:" in read.stderr:  # Running the paper row alone.
            return subprocess.run(command, input=data).returncode
        sys.stderr.buffer.write(read.stderr)
        return read.returncode

    payload = json.loads(read.stdout)
    doc = payload["document"]
    if (doc["_id"] != slug or doc.get("_draft") or str(doc["rev"]) != payload["rev"]
            or not payload.get("bpmlView")):
        print("Parity fixture has no matching native block read", file=sys.stderr)
        return 1
    ops = [{"op": "remove-block", "id": block["id"]} for block in doc["blocks"]]
    ops.extend({"op": "append-block", "block": block} for block in body["blocks"])
    batch = {"ifRev": doc["rev"], "bpmlView": payload["bpmlView"], "ops": ops}
    update = subprocess.run([bp, *routing, "bulldocs", "patch", slug, "--file", "-", "--yes", "-o", "json"],
                            input=json.dumps(batch).encode(), stdout=subprocess.PIPE)
    if update.returncode:
        sys.stdout.buffer.write(update.stdout)
        return update.returncode

    # Native proof is block-only. Publish the fixture's title and labels
    # using the scoped BPML read of exactly the revision we just wrote.
    rev = json.loads(update.stdout)["rev"]
    with tempfile.TemporaryDirectory() as directory:
        result = subprocess.run([bp, *routing, "paper", "pull", slug, "-o", "json"],
                                env={**os.environ, "BARKPARK_PAPER_DIR": directory},
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE)
        if result.returncode:
            return result.returncode
        anchor = json.loads((Path(directory) / "state.json").read_bytes())["papers"][slug]
        if int(anchor["rev"]) != rev or not anchor.get("view"):
            print("Parity fixture changed during reset or has no BPML proof", file=sys.stderr)
            return 1
        body.update(ifRev=rev, bpmlView=anchor["view"])
    return subprocess.run(command, input=json.dumps(body).encode()).returncode


def main(args):
    bp = os.environ["BARKDOWN_REAL_BP"]
    routing = []
    while args[:1] in (["-s"], ["-d"], ["-w"], ["-p"]):
        routing.extend(args[:2])
        args = args[2:]
    command = [bp, *routing, *args]
    if (os.environ.get("BARKDOWN_OWNED_RUNTIME") and
            args == ["bulldocs", "publish", "barkdown-editor-test", "--file", "-", "--yes", "-o", "json"]):
        return publish_fixture(bp, routing, command, args[2])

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
