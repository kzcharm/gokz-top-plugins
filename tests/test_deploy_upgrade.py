"""Check extension-free upgrades and preservation of existing runtime data."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "scripts/deploy-upgrade.sh"


@unittest.skipUnless(shutil.which("rsync"), "requires rsync")
class DeployUpgradeTest(unittest.TestCase):
    def test_plugin_only_package_preserves_prior_extension_and_config(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            package = root / "package"
            game = root / "game"
            relative = Path("addons/sourcemod/plugins/gokz-top-jumpstats.smx")
            source = package / relative
            installed = game / relative
            source.parent.mkdir(parents=True)
            installed.parent.mkdir(parents=True)
            (package / "materials").mkdir()
            (game / "cfg").mkdir()
            config = game / "cfg/server.cfg"
            config.write_text("existing configuration")
            extension = game / "addons/sourcemod/extensions/gokz_top_replay_fs.ext.so"
            extension.parent.mkdir()
            extension.write_bytes(b"keep loaded library")
            installed.write_bytes(b"old")
            source.write_bytes(b"new")
            for name in ("core", "servers", "profile", "maps", "records"):
                (source.parent / f"gokz-top-{name}.smx").write_bytes(b"v2")
            old = installed.parent / "gokz-top-replays.smx"
            old.write_bytes(b"legacy")
            shutil.copystat(installed, source)
            subprocess.run(["bash", str(SCRIPT), str(package), str(game)], check=True)
            self.assertFalse(old.exists())
            backup, = (installed.parent / "disabled").rglob(old.name)
            self.assertEqual(backup.read_bytes(), b"legacy")
            self.assertEqual((backup.parent / installed.name).read_bytes(), b"old")
            subprocess.run(["bash", str(SCRIPT), str(package), str(game)], check=True)
            self.assertEqual(list((installed.parent / "disabled").iterdir()), [backup.parent])
            self.assertEqual(config.read_text(), "existing configuration")
            self.assertEqual(extension.read_bytes(), b"keep loaded library")
            self.assertEqual(installed.read_bytes(), source.read_bytes())

    def test_missing_uploader_leaves_destination_untouched(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            game = root / "game"
            package = root / "package"
            game.mkdir()
            (package / "addons").mkdir(parents=True)
            (package / "materials").mkdir()
            result = subprocess.run(["bash", str(SCRIPT), str(package), str(game)])
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(list(game.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
