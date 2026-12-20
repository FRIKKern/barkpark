"""Exercise the parity adapter without invoking bp or a live server."""
import io
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest
from unittest.mock import patch


main = runpy.run_path(str(Path(__file__).with_name("barkdown-parity-bp.py")))["main"]


class ParityPaperReadTest(unittest.TestCase):
    def test_scoped_pulls_supply_only_the_matching_paper_and_revision(self):
        routing = ["-w", "acme", "-p", "rocket", "-d", "production"]
        proof = "a" * 64
        for slug in ("plan", "drafts.plan"):
            with self.subTest(slug=slug), tempfile.TemporaryDirectory() as tmp:
                saved = []

                def cli(command, **kwargs):
                    self.assertEqual(command[:1 + len(routing)], ["bp", *routing])
                    args = command[1 + len(routing):]
                    if args[:2] == ["paper", "pull"]:
                        self.assertEqual(args, ["paper", "pull", slug, "--blocks", "-o", "json"])
                        doc = {"_id": slug, "_draft": slug.startswith("drafts."), "rev": 7, "blocks": []}
                        result = {"document": doc, "rev": "7", "bpmlView": proof}
                    else:
                        self.assertEqual(args[:3], ["bulldocs", "patch", slug])
                        saved.append(json.loads(kwargs["input"]))
                        result = {"rev": 8}
                    return subprocess.CompletedProcess(command, 0, stdout=json.dumps(result).encode())

                with patch.dict(os.environ, RUNNER_TEMP=tmp, BARKDOWN_REAL_BP="bp"), \
                     patch("os.execv", side_effect=AssertionError("skipped parity adapter")), \
                     patch("subprocess.run", side_effect=cli), patch("sys.stdout"), patch("sys.stdin") as stdin:
                    main([*routing, "doc", "get", "paper", slug, "--perspective", "raw", "-o", "json"])
                    stale = {"ifRev": 7, "ops": [], "bpmlView": "b" * 64}
                    for body in ({"ifRev": 7, "ops": []}, stale, {"ifRev": 8, "ops": []}):
                        stdin.buffer = io.BytesIO(json.dumps(body).encode())
                        main([*routing, "bulldocs", "patch", slug, "--file", "-", "--yes", "-o", "json"])
                self.assertEqual(saved, [{"ifRev": 7, "ops": [], "bpmlView": proof}, stale, {"ifRev": 8, "ops": []}])

    def test_barkdown_pull_and_raw_read_share_one_image_projection(self):
        server = "http://127.0.0.1:4000"
        routing = ["-s", server, "-d", "production", "-w", "default", "-p", "default"]
        original = {"_id": "notes", "rev": 1, "blocks": [{"type": "image", "id": "i"}]}
        revealed = dict(original, blocks=[dict(original["blocks"][0], alt="Visible now")])

        def response(doc, view):
            payload = {"document": doc, "rev": "1", "bpmlView": view}
            return subprocess.CompletedProcess([], 0, stdout=json.dumps(payload).encode())

        with tempfile.TemporaryDirectory() as tmp, \
             patch.dict(os.environ, RUNNER_TEMP=tmp, BARKDOWN_REAL_BP="bp", BARKPARK_PAPER_DIR=tmp), \
             patch("os.execv", side_effect=AssertionError("unexpected CLI fallback")), \
             patch("subprocess.run", side_effect=[response(original, "a"*64), response(revealed, "b"*64)]) as cli, \
             patch("sys.stdout") as stdout:
            self.assertEqual(main([*routing, "paper", "pull", "notes", "-o", "json"]), 0)
            state = json.loads((Path(tmp) / "state.json").read_text())
            self.assertEqual(state["papers"]["notes"], {"server": server, "rev": "1", "view": "a"*64})
            get = [*routing, "doc", "get", "paper", "notes", "--perspective", "raw", "-o", "json"]
            self.assertEqual(main(get), 0)
            self.assertEqual(json.loads(stdout.buffer.write.call_args.args[0]), original)
            self.assertEqual(cli.call_count, 1)
            self.assertEqual(main(get), 0)
            self.assertEqual(cli.call_count, 2)
            self.assertEqual(json.loads(stdout.buffer.write.call_args.args[0]), revealed)


if __name__ == "__main__":
    unittest.main()
