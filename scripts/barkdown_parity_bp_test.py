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
                    if args[:2] == ["doc", "get"]:
                        result = {"_id": slug, "_draft": slug.startswith("drafts."), "rev": 7, "blocks": []}
                    elif args[:2] == ["paper", "pull"]:
                        self.assertEqual(args, ["paper", "pull", slug, "-o", "json"])
                        state = {"papers": {slug: {"rev": "7", "view": proof}}}
                        (Path(kwargs["env"]["BARKPARK_PAPER_DIR"]) / "state.json").write_text(json.dumps(state))
                        result = {}
                    else:
                        self.assertEqual(args[:3], ["bulldocs", "patch", slug])
                        saved.append(json.loads(kwargs["input"]))
                        result = {"rev": 8}
                    return subprocess.CompletedProcess(command, 0, stdout=json.dumps(result).encode())

                with patch.dict(os.environ, RUNNER_TEMP=tmp, BARKDOWN_REAL_BP="bp"), \
                     patch("os.execv", side_effect=AssertionError("skipped parity adapter")), \
                     patch("subprocess.run", side_effect=cli), patch("sys.stdout"), patch("sys.stdin") as stdin:
                    main([*routing, "doc", "get", "paper", slug, "--perspective", "raw", "-o", "json"])
                    for rev in (7, 8):
                        stdin.buffer = io.BytesIO(json.dumps({"ifRev": rev, "ops": []}).encode())
                        main([*routing, "bulldocs", "patch", slug, "--file", "-", "--yes", "-o", "json"])
                self.assertEqual(saved, [{"ifRev": 7, "ops": [], "bpmlView": proof}, {"ifRev": 8, "ops": []}])


if __name__ == "__main__":
    unittest.main()
