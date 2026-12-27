"""Export main-course layouts for the GOKZ.TOP splits importer using local BSP files."""

import argparse
import hashlib
import json
import re
import tempfile
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from catalog import CATALOG, load_catalog, require


# UUIDv7 uses the snapshot's release time, never the build machine's clock.
RELEASE_MS = 1798243200000  # 2026-12-26 00:00:00 UTC
EXPORTS = CATALOG.parent / ".local" / "exports"


def positive(value):
    value = int(value)
    if not 1 <= value <= 2147483647:
        raise ValueError("expected a positive SourcePawn integer")
    return value


def layout_id(epoch_ms, identity):
    # Freeze all 74 variable bits from the versioned content so independent
    # exports have the same ID. A local enable/disable toggle is not a revision.
    digest = hashlib.sha256(identity).digest()
    raw = bytearray(epoch_ms.to_bytes(6, "big") + digest[:10])
    raw[6] = 0x70 | (raw[6] & 0x0F)
    raw[8] = 0x80 | (raw[8] & 0x3F)
    return uuid.UUID(bytes=bytes(raw))


def marker(cp, versions):
    # Keep an explicit key when an insertion or deletion changes the viewer's numbering.
    key = cp.get("split_key", f"cp{cp['number']}")
    require(isinstance(key, str) and re.fullmatch(r"[a-zA-Z0-9_]{1,31}", key),
            f"invalid split key {key!r}")
    version = positive(cp.get("split_version", 1))
    require(versions.get(key, version) >= version, f"{key} cannot revert to an older version")
    require(len(cp["poly"]) <= 24, f"{key} exceeds 24 vertices")
    # sm-json reads Int and Float cells separately and does not decode \u escapes.
    name = cp["name"] or f"Checkpoint {cp['number']}"
    name = name.replace(" · ", " - ").replace("–", "-")
    require(name.isascii() and name.isprintable(), f"{key} needs a printable ASCII label")
    item = {
        "key": key,
        "version": versions.get(key, version),
        "name": name,
        "kind": cp["kind"],
        "poly": [[float(v) for v in point] for point in cp["poly"]],
    }
    if cp["kind"] == "gate":
        axis = 0 if cp["dir"][0] else 1
        item.update(axis=axis, sign=int(cp["dir"][axis]))
    elif cp["kind"].startswith("teleport"):
        destination = cp["destination"]
        require(destination.isascii() and destination.isprintable() and len(destination) < 128,
                f"{key} needs a printable ASCII destination")
        item.update(kind="teleport", hammer=positive(cp["hammer"]), destination=destination)
    return item


def definition(route, versions):
    markers = [marker(cp, versions) for cp in route["checkpoints"] if cp["is_split_end"]]
    require(len(markers) <= 64, f"{route['map']} exceeds 64 timed markers")
    keys = {m["key"] for m in markers}
    require(len(keys) == len(markers), f"{route['map']} contains duplicate split keys")
    unknown = versions.keys() - keys
    require(not unknown, f"unknown timed markers on {route['map']}: {sorted(unknown)}")
    data = {"schema_version": 1, "is_unordered": route["is_unordered"], "markers": markers}
    payload = json.dumps(data, separators=(",", ":"), allow_nan=False).encode("ascii")
    require(len(payload) < 65535, f"{route['map']} definition too large")
    return payload


def checksum(path, size):
    require(path.stat().st_size == size, f"{path} does not match the catalog BSP size")
    digest = hashlib.sha256()
    with path.open("rb") as source:
        while block := source.read(1024 * 1024):
            digest.update(block)
        require(source.tell() == size, f"{path} changed while hashing")
    return digest.hexdigest()


def publish(path, content):
    """Keep the previous output intact until the new file is fully written."""
    path.parent.mkdir(parents=True, exist_ok=True)
    handle = tempfile.NamedTemporaryFile(dir=path.parent, delete=False)
    pending = Path(handle.name)
    try:
        with handle:
            handle.write(content)
        pending.replace(path)
    finally:
        pending.unlink(missing_ok=True)


def export_hashes(args):
    # A server can bootstrap an uncataloged map from the website using only its BSP.
    names = [args.map] if args.map is not None else sorted(p.stem for p in args.maps.glob("*.bsp"))
    require(names, f"no BSP files in {args.maps}")
    for name in names:
        require(re.fullmatch(r"[a-zA-Z0-9_!-]+", name), f"invalid map name {name!r}")

    def metadata(name):
        path = args.maps / (name + ".bsp")
        size = positive(path.stat().st_size)
        return f"{checksum(path, size)} {size}\n".encode("ascii")

    with ThreadPoolExecutor(max_workers=4) as pool:
        lines = list(pool.map(metadata, names))
    for name, line in zip(names, lines):
        publish(args.output / (name + ".sha256"), line)
    print(f"Exported {len(names)} BSP hashes to {args.output.resolve()}")


def export(routes, args):
    versions = {}
    for pair in args.marker_version:
        key, value = pair.split("=", 1)
        require(key not in versions, f"duplicate version for {key}")
        versions[key] = positive(value)

    jobs = []
    for route in routes:
        name = route["map"]
        path = args.maps / (name + ".bsp")
        jobs.append((name, path, route["bsp_bytes"], definition(route, versions)))

    # Prepare the complete batch first. A wrong map must not publish half a set.
    with ThreadPoolExecutor(max_workers=4) as pool:
        hashes = list(pool.map(lambda job: checksum(job[1], job[2]), jobs))
    records = []
    for (name, _, size, payload), digest in zip(jobs, hashes):
        fields = f"{digest} {size} {args.mode} {args.revision} {args.timing_version}"
        identity = f"gokz-top-splits {name} 0 {fields}\n".encode("ascii") + payload
        layout = layout_id(args.epoch_ms, identity)
        if args.site_json:
            records.append({
                "id": str(layout), "map": name, "course": 0, "bsp_sha256": digest,
                "bsp_size": size, "mode": args.mode, "revision": args.revision,
                "timing_version": args.timing_version, "is_enabled": not args.disabled,
                "definition": json.loads(payload),
            })
        else:
            header = f"{layout} {fields} {int(not args.disabled)}\n".encode("ascii")
            publish(args.output / f"{name}.json", header + payload + b"\n")
    if args.site_json:
        body = json.dumps({"data": records}, separators=(",", ":"), allow_nan=False)
        publish(args.site_json, body.encode("utf-8"))
    print(f"Exported {len(jobs)} layouts to {(args.site_json or args.output).resolve()}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("maps", type=Path, help="directory containing the compiled .bsp files")
    parser.add_argument("--map", help="export one map by name")
    parser.add_argument("-o", "--output", type=Path, default=EXPORTS, help="default .local/exports")
    output = parser.add_mutually_exclusive_group()
    output.add_argument("--site-json", type=Path, metavar="PATH",
                        help="write one website import file instead of server seeds")
    output.add_argument("--hash-only", action="store_true",
                        help="write .sha256 metadata for local BSPs without using the catalog")
    parser.add_argument("--mode", type=int, default=-1, choices=(-1, 0, 1, 2, 3),
                        help="GOKZ mode, or -1 to share the layout across modes")
    parser.add_argument("--revision", type=positive, default=1)
    parser.add_argument("--timing-version", type=positive, default=1)
    parser.add_argument("--epoch-ms", type=int, default=RELEASE_MS,
                        help="stable release timestamp in Unix milliseconds")
    parser.add_argument("--marker-version", action="append", default=[], metavar="KEY=V",
                        help="override a timed marker version on --map, repeatable")
    parser.add_argument("--disabled", action="store_true", help="import layouts as disabled")
    args = parser.parse_args()
    try:
        require(0 <= args.epoch_ms < 2**48, "release timestamp exceeds the UUIDv7 range")
        require(args.map or not args.marker_version, "--marker-version requires --map")
        if args.hash_only:
            export_hashes(args)
            return
        routes = load_catalog()
        if args.map is not None:
            routes = [r for r in routes if r["map"] == args.map]
            require(routes, f"unknown map {args.map}")
        export(routes, args)
    except (OSError, ValueError, KeyError, TypeError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
