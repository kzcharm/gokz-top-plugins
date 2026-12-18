"""One-time offline export of unfinished 0.3/0.4 jobs. Stop every uploader first."""
import argparse
from contextlib import closing
from pathlib import Path
import os
import shutil
import sqlite3
import struct
import tempfile
import uuid


def publish(path, *, data=None, source=None):
    """Publish a complete file, tolerating a previous interrupted export."""
    if path.exists():
        if path.is_symlink() or path.read_bytes() != (data if source is None else source.read_bytes()):
            raise ValueError(f"Existing file differs: {path.name}")
        return
    temp = None
    try:
        with tempfile.NamedTemporaryFile(dir=path.parent, suffix=".part", delete=False) as out:
            temp = Path(out.name)
            if source is None:
                out.write(data)
            else:
                with source.open("rb") as replay:
                    shutil.copyfileobj(replay, out)
        os.replace(temp, path)
    finally:
        if temp is not None:
            temp.unlink(missing_ok=True)


def migrate(root):
    database = root / "sqlite/gokz-top-replays.sq3"
    spool = root / "gokz-top-replays"
    queue = spool / "queue"
    marker = spool / "sqlite-export-complete"
    if marker.exists():
        print("Already exported. No files changed.")
        return
    count = 0
    with closing(sqlite3.connect(database.resolve().as_uri() + "?mode=ro", uri=True)) as db:
        db.row_factory = sqlite3.Row
        tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        if "jobs" not in tables:
            raise ValueError("Missing replay jobs table")
        queue.mkdir(mode=0o700, parents=True, exist_ok=True)
        for table in ("jobs", "reports"):
            if table not in tables:
                continue
            for row in db.execute(f"SELECT * FROM {table} WHERE state NOT IN ('done','rejected')"):
                state = row["state"]
                # The old scanner resumed spooling jobs once a snapshot existed.
                # Validate and copy that snapshot below before publishing.
                if table == "jobs" and state == "spooling":
                    state = "pending"
                if state not in ("pending", "auth", "exhausted"):
                    raise ValueError(f"Resolve {table} row {row['id']} in state {state} before upgrading")
                url = row["environment"].encode()
                if not 0 < len(url) < 512:
                    raise ValueError(f"Invalid environment in {table} row {row['id']}")
                # Stable names make interrupted exports repeatable before startup.
                job = str(uuid.uuid5(uuid.NAMESPACE_URL, f"gokz-top-replays/{table}/{row['id']}"))
                body = b""
                if table == "reports":
                    kind = 3
                    body = row["body"].encode()
                    if not 0 < len(body) < 12288:
                        raise ValueError(f"Invalid report length in row {row['id']}")
                else:
                    source = row["source"] if "source" in row.keys() else ""
                    if source and str(uuid.UUID(source)) != source:
                        raise ValueError(f"Invalid replay ID in row {row['id']}")
                    if row["signature"].startswith("uuid:") and source:
                        kind = 1
                        job = source
                        original = root / "gokz-replays/_jumps" / f"{job}.replay"
                        if original.is_symlink() or not original.is_file():
                            raise ValueError(f"Missing original replay for row {row['id']}")
                    else:
                        kind = 2
                        original = spool / f"{source or int(row['id'])}.replay"
                        if original.is_symlink() or not original.is_file():
                            raise ValueError(f"Missing private snapshot for row {row['id']}")
                        publish(spool / f"{job}.replay", source=original)
                due = row["next"] if state == "pending" else 0
                name = f"{job}.{row['attempts']}.{due}.{state}"
                publish(queue / name, data=struct.pack("<BH", kind, len(url)) + url + body)
                count += 1
    publish(marker, data=f"{count}\n".encode())
    print(f"Exported {count} outstanding jobs. The original database and files were preserved.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("data", type=Path, help="SourceMod data directory")
    migrate(parser.parse_args().data)
