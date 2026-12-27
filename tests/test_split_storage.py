"""Exercise the split plugin's SQL offline against the stock SQLite table shape."""
import json
from pathlib import Path
import re
import sqlite3
import unittest


SOURCE = Path(__file__).resolve().parents[1] / "addons/sourcemod/scripting/gokz-top-splits"
BSP = "ab" * 32
LAYOUT = "019f0000-0000-7000-8000-000000000001"


def statements(module):
    # Join SourcePawn line continuations and use the plugin's SQL literals.
    source = (SOURCE / f"{module}.sp").read_text(encoding="utf-8")
    return re.findall(r'"([^"]*)"', re.sub(r"\\\n[ \t]*", "", source))


def sql(strings, prefix):
    matches = [s for s in strings if s.startswith(prefix)]
    if len(matches) != 1:
        raise AssertionError(f"Expected one SQL statement beginning with {prefix!r}")
    return matches[0]


SCHEMA = statements("database")
RECORDS = statements("records")
PB = statements("personal_best")


class SplitStorageTest(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.db.executescript("""
            PRAGMA foreign_keys=ON;
            CREATE TABLE MapCourses(MapCourseID INTEGER PRIMARY KEY, MapID INTEGER, Course INTEGER);
            INSERT INTO MapCourses VALUES(6,8,0),(7,8,1);
            CREATE TABLE Times(TimeID INTEGER PRIMARY KEY, SteamID32 INTEGER, MapCourseID INTEGER,
                Mode INTEGER, Style INTEGER, RunTime INTEGER, Teleports INTEGER);
            INSERT INTO Times VALUES(1,10,6,2,0,18000,0);
        """)

    def migrate(self, storage="TEXT"):
        columns = {r[1] for r in self.db.execute(sql(SCHEMA, "PRAGMA table_info("))}
        self.db.execute(sql(SCHEMA, "CREATE TABLE IF NOT EXISTS course_split (id TEXT") % storage)
        if "course_split_id" not in columns:
            self.db.execute(sql(SCHEMA, "ALTER TABLE Times ADD COLUMN course_split_id"))
        if "split_times" not in columns:
            self.db.execute(sql(SCHEMA, "ALTER TABLE Times ADD COLUMN split_times " + storage))
        for statement in SCHEMA:
            if statement.startswith("CREATE INDEX IF NOT EXISTS") and " ON Times(" in statement:
                self.db.execute(statement)

    def check_layouts(self, binary):
        for _ in range(2):
            self.migrate("BLOB" if binary else "TEXT")
        self.assertEqual(self.db.execute("SELECT RunTime,course_split_id,split_times FROM Times").fetchone(),
                         (18000, None, None))
        indexes = {r[1] for r in self.db.execute("PRAGMA index_list(Times)")}
        self.assertEqual(indexes, {"record_course_split", "record_split_pb"})

        def seed(n, mode=-1, revision=1, enabled=1, course=6, bsp=BSP):
            key = LAYOUT[:-1] + str(n)
            statement = sql(SCHEMA, "%s INTO %s (id,map_course_id") % (
                "INSERT OR IGNORE", "course_split", key, course, mode, bsp, revision, 1, enabled,
                "jsonb(" if binary else "", '{"markers":[]}', ")" if binary else "", "")
            self.db.execute(statement)
            return key

        seed(1)
        seed(2)  # Different ID for the same immutable revision.
        disabled = seed(3, revision=2, enabled=0)
        override = seed(4, mode=2)
        seed(5, revision=3, course=7)
        seed(6, revision=4, bsp="cd" * 32)
        self.assertEqual(self.db.execute("SELECT id FROM course_split WHERE map_course_id=6 "
                                         "AND mode=-1 AND revision=1").fetchall(), [(LAYOUT,)])
        select = sql(SCHEMA, "SELECT s.mode,") % (
            "json(s.definition)" if binary else "s.definition", "course_split", 6, BSP, "course_split")
        rows = self.db.execute(select).fetchall()
        self.assertEqual([(r[1], r[3]) for r in rows], [(disabled, 0), (override, 1)])
        self.assertEqual(json.loads(rows[0][4]), {"markers": []})
        for column in ("revision", "timing_version"):
            with self.assertRaises(sqlite3.IntegrityError):
                self.db.execute(f"UPDATE course_split SET {column}=0 WHERE id=?", (LAYOUT,))
        self.db.execute("UPDATE Times SET course_split_id=?", (LAYOUT,))
        self.db.execute("DELETE FROM course_split WHERE id=?", (LAYOUT,))
        self.assertEqual(self.db.execute("SELECT course_split_id FROM Times").fetchone(), (None,))

    def test_text_migration(self):
        self.check_layouts(False)

    def test_existing_indexes_survive_upgrade(self):
        self.db.execute("CREATE INDEX record_split_pro ON Times(SteamID32,MapCourseID,Mode,Style,RunTime,TimeID) "
                        "WHERE Teleports=0")
        self.migrate()
        self.assertIn("record_split_pro", {r[1] for r in self.db.execute("PRAGMA index_list(Times)")})

    def test_jsonb_migration(self):
        try:
            self.db.execute(sql(SCHEMA, "SELECT typeof(jsonb("))
        except sqlite3.OperationalError as exc:
            if "no such function" not in str(exc):
                raise
            self.skipTest("SQLite lacks JSONB")
        self.check_layouts(True)

    def test_attachment_and_pb(self):
        self.migrate()
        self.db.execute("INSERT INTO course_split VALUES(?,6,-1,?,1,1,1,'{}',CURRENT_TIMESTAMP)", (LAYOUT, BSP))
        watermark = self.db.execute(sql(RECORDS, "SELECT COALESCE(MAX(TimeID)")).fetchone()[0]
        self.db.executemany("INSERT INTO Times(TimeID,SteamID32,MapCourseID,Mode,Style,RunTime,Teleports) "
                            "VALUES(?,10,6,2,?,?,?)", [(2, 1, 9000, 0), (3, 0, 17000, 1), (4, 0, 18000, 0)])
        match = sql(RECORDS, "SteamID32=%s AND MapCourseID=") % (10, 6, 2, 0, 18000, 0, watermark)
        resolve = sql(RECORDS, "SELECT TimeID FROM Times") % match
        self.assertEqual(self.db.execute(resolve).fetchall(), [(4,)])
        update = sql(RECORDS, "UPDATE Times SET course_split_id=") % (LAYOUT, "", "[5000]", "", 4, match)
        self.assertEqual(self.db.execute(update).rowcount, 1)
        self.assertEqual(self.db.execute(update).rowcount, 0)

        # Faster runs by another player, on the bonus or in another mode must not win.
        self.db.executemany("INSERT INTO Times(SteamID32,MapCourseID,Mode,Style,RunTime,Teleports) "
                            "VALUES(?,?,?,0,8500,0)", [(11, 6, 2), (10, 7, 2), (10, 6, 1)])

        def best(bsp=BSP, timing=1):
            query = sql(PB, "SELECT r.elapsed,") % (
                "r.split_times", "s.definition", "RunTime", "Times", "SteamID32", 10, "MapCourseID", 6,
                2, 0, "RunTime,TimeID", "course_split", 6, bsp, timing)
            return self.db.execute(query).fetchone()[:3]

        self.assertEqual(best(), (17000, None, None))  # Fastest used a teleport and has no splits.
        self.db.execute("DELETE FROM Times WHERE TimeID=3")
        self.assertEqual(best(), (18000, None, None))  # Earlier tie without splits wins.
        self.db.execute("DELETE FROM Times WHERE TimeID=1")
        self.assertEqual(best(), (18000, "[5000]", LAYOUT))
        self.assertIsNone(best(bsp="cd" * 32)[2])
        self.assertIsNone(best(timing=2)[2])
        self.db.execute("INSERT INTO Times(SteamID32,MapCourseID,Mode,Style,RunTime,Teleports,course_split_id,split_times) "
                        "VALUES(10,6,2,0,16500,2,?,'[4000]')", (LAYOUT,))
        self.assertEqual(best(), (16500, "[4000]", LAYOUT))


if __name__ == "__main__":
    unittest.main()
