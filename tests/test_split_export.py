"""Verify the split exporter against temporary BSPs without a server or website."""

import hashlib
import io
import json
import sys
import tempfile
import unittest
import uuid
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch

TOOLS = Path(__file__).resolve().parents[1] / "course-splits"
with patch.object(sys, "path", [str(TOOLS), *sys.path]):
    import export


class SplitExportTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.maps = self.root / "maps"
        self.maps.mkdir()
        self.out = self.root / "seeds"
        self.site = self.root / "website" / "layouts.json"
        self.routes = []
        for name in ("kz_first", "kz_second"):
            data = name.encode("ascii")
            (self.maps / f"{name}.bsp").write_bytes(data)
            self.routes.append({
                "map": name, "bsp_bytes": len(data), "is_unordered": False,
                "checkpoints": [{
                    "number": 2, "kind": "landing", "name": "Upper deck",
                    "poly": [[0, 0, 1], [1, 0, 1], [1, 1, 1]], "is_split_end": True,
                }],
            })
        catalog = patch.object(export, "load_catalog", return_value=self.routes)
        self.load_catalog = catalog.start()
        self.addCleanup(catalog.stop)

    def cli(self, *args):
        argv = ["export.py", str(self.maps), "-o", str(self.out), *map(str, args)]
        with patch.object(sys, "argv", argv), redirect_stdout(io.StringIO()):
            export.main()

    def rejected(self, *args):
        with self.assertRaises(SystemExit) as exc, redirect_stderr(io.StringIO()):
            self.cli(*args)
        self.assertEqual(exc.exception.code, 2)

    def test_import_uses_the_same_uuid_definition_and_options_as_the_seed(self):
        options = ("--map", "kz_second", "--revision", "3", "--timing-version", "2",
                   "--mode", "1", "--marker-version", "cp2=7", "--disabled")
        with patch.object(export, "checksum", wraps=export.checksum) as checksum:
            self.cli("--site-json", self.site, *options)
            checksum.assert_called_once()
        self.assertFalse(self.out.exists())
        self.cli(*options)
        header, body = (self.out / "kz_second.json").read_bytes().splitlines()
        layout, digest, size, mode, revision, timing, enabled = header.decode().split()
        self.assertEqual(uuid.UUID(layout).version, 7)
        self.assertEqual((mode, revision, timing, enabled), ("1", "3", "2", "0"))
        self.assertEqual(json.loads(body)["markers"][0]["version"], 7)
        self.assertEqual(json.loads(self.site.read_bytes()), {"data": [{
            "id": layout, "map": "kz_second", "course": 0, "bsp_sha256": digest,
            "bsp_size": int(size), "mode": 1, "revision": 3, "timing_version": 2,
            "is_enabled": False, "definition": json.loads(body),
        }]})

    def test_batch_keeps_previous_import_on_invalid_bsp_or_publish_failure(self):
        self.cli("--site-json", self.site)
        original = self.site.read_bytes()
        rows = json.loads(original)["data"]
        self.assertEqual([r["map"] for r in rows], ["kz_first", "kz_second"])
        self.assertTrue(all(r["is_enabled"] is True for r in rows))
        with patch.object(Path, "replace", side_effect=OSError("write failed")):
            self.rejected("--site-json", self.site, "--revision", "2")
        self.assertEqual(list(self.site.parent.iterdir()), [self.site])
        self.assertEqual(self.site.read_bytes(), original)
        (self.maps / "kz_second.bsp").write_bytes(b"wrong length")
        self.rejected("--site-json", self.site)
        self.assertEqual(self.site.read_bytes(), original)

    def test_hash_bootstrap_needs_no_catalog_and_can_select_one_map(self):
        data = b"new map"
        (self.maps / "kz_new.bsp").write_bytes(data)
        self.cli("--hash-only", "--map", "kz_new")
        target = self.out / "kz_new.sha256"
        self.assertEqual(list(self.out.iterdir()), [target])
        self.assertEqual(target.read_bytes(), f"{hashlib.sha256(data).hexdigest()} 7\n".encode())
        self.cli("--hash-only")
        self.assertEqual({p.name for p in self.out.iterdir()},
                         {"kz_first.sha256", "kz_second.sha256", "kz_new.sha256"})
        self.load_catalog.assert_not_called()

    def test_rejects_unsafe_names_and_conflicting_outputs(self):
        self.rejected("--hash-only", "--map", "../kz_first")
        self.rejected("--site-json", self.site, "--hash-only")
        self.rejected("--site-json", self.site, "--map", "kz_missing")
        self.assertFalse(self.site.exists())
        self.assertFalse(self.out.exists())


if __name__ == "__main__":
    unittest.main()
