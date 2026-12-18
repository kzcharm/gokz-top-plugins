"""Offline migration and shared-directory contention tests."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from pathlib import Path
import runpy
import sqlite3
import struct
import tempfile
import threading
import unittest

ROOT = Path(__file__).resolve().parents[1]
migrate = runpy.run_path(str(ROOT / "scripts/migrate-jump-queue.py"))["migrate"]
URL = "https://example.test/v1"
JUMP = "018f0000-0000-7000-8000-000000000001"


class JumpQueueTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.spool = self.root / "gokz-top-replays"
        self.queue = self.spool / "queue"
        self.spool.mkdir()
        (self.root / "sqlite").mkdir()
        self.db = self.root / "sqlite/gokz-top-replays.sq3"
        with closing(sqlite3.connect(self.db)) as db:
            db.execute("CREATE TABLE jobs(id INTEGER PRIMARY KEY, environment, signature, state, attempts, next)")
            db.executemany("INSERT INTO jobs VALUES(?,?,?,?,?,?)", [
                (12, URL, "old", "pending", 2, 123),
                (17, URL, "done", "done", 1, 0),
                (23, URL, "bad", "rejected", 1, 0),
            ])
            db.commit()

    def test_old_queue_and_competing_claims(self):
        original = self.spool / "12.replay"
        original.write_bytes(b"synthetic")
        before = self.db.read_bytes()
        migrate(self.root)
        migrate(self.root)
        self.assertEqual(self.db.read_bytes(), before)
        job, = self.queue.iterdir()
        self.assertTrue(job.name.endswith(".2.123.pending"))
        self.assertEqual(job.read_bytes(), struct.pack("<BH", 2, len(URL)) + URL.encode())
        self.assertEqual((self.spool / (job.name[:36] + ".replay")).read_bytes(), original.read_bytes())
        barrier = threading.Barrier(2)
        lock = self.queue / f"{job.name[:36]}.lock"

        def claim(due):
            target = self.queue / f"{job.name[:36]}.3.{due}.claimed"
            barrier.wait(timeout=5)
            try:
                lock.mkdir()
            except FileExistsError:
                return False
            try:
                job.rename(target)
                return True
            except FileNotFoundError:
                return False
            finally:
                lock.rmdir()

        with ThreadPoolExecutor(max_workers=2) as workers:
            for _ in range(120):
                self.assertEqual(sum(workers.map(claim, [200, 201])), 1)
                winner, = self.queue.iterdir()
                self.assertEqual(winner.suffix, ".claimed")
                winner.rename(job)

    def test_uuid_report_and_missing_snapshot_recovery(self):
        with closing(sqlite3.connect(self.db)) as db:
            db.execute("ALTER TABLE jobs ADD COLUMN source TEXT DEFAULT ''")
            db.execute("UPDATE jobs SET state='auth',source=?,signature=? WHERE id=12", (JUMP, "uuid:" + JUMP))
            db.execute("INSERT INTO jobs VALUES(33,?,'legacy','spooling',0,0,'')", (URL,))
            db.execute("CREATE TABLE reports(id INTEGER PRIMARY KEY, environment, body, state, attempts, next)")
            db.execute("INSERT INTO reports VALUES(1,?,?,'exhausted',8,420)", (URL, '{"distance":281.8}'))
            db.commit()
        original = self.root / "gokz-replays/_jumps" / (JUMP + ".replay")
        original.parent.mkdir(parents=True)
        original.write_bytes(b"keep")
        with self.assertRaises(ValueError):
            migrate(self.root)
        self.assertFalse((self.spool / "sqlite-export-complete").exists())
        (self.spool / "33.replay").write_bytes(b"legacy")
        migrate(self.root)
        self.assertEqual(len(list(self.queue.iterdir())), 3)
        recovered, = self.queue.glob("*.0.0.pending")
        self.assertEqual((self.spool / (recovered.name[:36] + ".replay")).read_bytes(), b"legacy")
        self.assertEqual((self.queue / f"{JUMP}.2.0.auth").read_bytes(), struct.pack("<BH", 1, len(URL)) + URL.encode())
        report, = self.queue.glob("*.8.0.exhausted")
        self.assertEqual(report.read_bytes(), struct.pack("<BH", 3, len(URL)) + URL.encode() + b'{"distance":281.8}')
        self.assertEqual(original.read_bytes(), b"keep")


if __name__ == "__main__":
    unittest.main()
