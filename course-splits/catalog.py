"""Check the offline course layouts and optionally reproduce the review CSV."""

import argparse
import csv
import hashlib
import json
import math
import re
import zipfile
from decimal import Decimal, ROUND_HALF_UP
from pathlib import Path


CATALOG = Path(__file__).with_name("catalog.json")
TICKRATE = 128
KINDS = {"gate", "landing", "teleport entry", "teleport arrival"}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def validate_marker(mark, ticks):
    kind = mark["kind"]
    require(kind in KINDS, f"unknown marker kind {kind!r}")
    points = mark["poly"]
    require(len(points) >= 3 and all(
        len(p) == 3 and all(math.isfinite(x) for x in p) for p in points
    ), "expected a polygon of finite XYZ points")
    require(len(set(map(tuple, points))) >= 3, "degenerate polygon")
    if kind == "gate":
        direction = mark["dir"]
        require(direction in ([1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0]),
                "expected a horizontal unit normal")
        axis = 0 if direction[0] else 1
        require(len({p[axis] for p in points}) == 1, "gate plane disagrees with direction")
        require(len({p[2] for p in points}) > 1, "gate has no height")
    else:
        require(mark["dir"] is None, "only a gate can have a direction")
    if kind in {"landing", "teleport arrival"}:
        require(len({p[2] for p in points}) == 1, "landing is not horizontal")
    if kind.startswith("teleport"):
        require(isinstance(mark["hammer"], int) and mark["hammer"] > 0 and mark["destination"],
                "transfer needs trigger and destination")
    if kind == "teleport arrival":
        require(mark["tick"] < mark["landingFrame"] < ticks, "invalid arrival tick")
    else:
        require(mark["landingFrame"] is None, "unexpected arrival tick")


def validate_route(route):
    ticks = route["run_ticks"]
    require(re.fullmatch(r"[a-z0-9_!-]+", route["map"]), "unexpected map name")
    require(isinstance(route["id"], int) and route["id"] >= 0, "invalid viewer ID")
    for field in ("is_unordered", "is_curated", "is_review_priority"):
        require(type(route[field]) is bool, f"invalid {field}")
    require(route["course"] == 0 and route["bsp_bytes"] > 0, "invalid main course or BSP size")
    require(isinstance(ticks, int) and ticks > 0, "invalid reference duration")
    require(route["replay"] == route["map"] + "-canonical.replay", "wrong replay name")
    sample = route["sample_check"]
    require(sample["ticks"] == ticks and sample["is_exact"], "reference requires a fresh check")
    require(0 <= sample["matched"] <= sample["total"], "invalid sample totals")
    if "sample_mode_counts" in route:
        require(sum(route["sample_mode_counts"].values()) == sample["total"],
                "mode counts disagree with sample total")

    ends = []
    previous = 0
    for number, mark in enumerate(route["checkpoints"], 1):
        try:
            require(mark["number"] == number, "unexpected checkpoint number")
            require(type(mark["is_split_end"]) is bool, "expected a split assignment")
            require(isinstance(mark["tick"], int) and previous < mark["tick"] < ticks,
                    "checkpoint out of sequence")
            previous = mark["tick"]
            validate_marker(mark, ticks)
            if mark["is_split_end"]:
                require(sample["matched"] <= mark["sample_hits"] <= sample["total"],
                        "invalid marker coverage")
                ends.append(mark)
            else:
                require(mark["sample_hits"] is None, "unexpected timed hits for practice marker")
        except (KeyError, TypeError, ValueError) as error:
            raise ValueError(f"checkpoint {number}: {error}") from error

    require(not route["is_unordered"] or not ends, "free-order layout imposes a sequence")
    require(route["bounds"] == [0, *[m["tick"] for m in ends], ticks], "inconsistent bounds")
    require(sample["splits"] == [m["number"] for m in ends], "stale sample sequence")
    require(sample["hits"] == [m["sample_hits"] for m in ends], "stale marker counts")

    sources = route["source_sha256"]
    hashes = [route["sha256"], *sources]
    if "comparison" in route:
        hashes.append(route["comparison"]["sha256"])
    require(all(re.fullmatch("[0-9a-f]{64}", digest) for digest in hashes), "invalid SHA-256")
    spans = route["spans"]
    require(all(type(value) is int for span in spans for value in span), "non-integer replay span")
    require({i for i, _, _ in spans} == set(range(len(sources))), "wrong source indices")
    require(all(0 <= start < end for _, start, end in spans), "invalid replay span")
    require(sum(end - start for _, start, end in spans) == ticks, "spans do not cover the run")


def load_catalog(path=CATALOG):
    data = json.loads(path.read_bytes())
    require(data["is_synthetic"] and data["course"] == 0 and data["tickrate"] == TICKRATE,
            "expected synthetic 128 Hz main-course references")
    routes = data["routes"]
    require(routes, "empty catalog")
    for field in ("map", "id"):
        require(len({r[field] for r in routes}) == len(routes), f"duplicate {field}")
    for route in routes:
        try:
            validate_route(route)
        except (KeyError, TypeError, ValueError) as error:
            raise ValueError(f"{route['map']}: {error}") from error
    return routes


def check_replays(routes, archive):
    with zipfile.ZipFile(archive) as bundle:
        for route in routes:
            with bundle.open("synthetic/" + route["replay"]) as source:
                digest = hashlib.file_digest(source, "sha256").hexdigest()
            require(digest == route["sha256"], f"{route['map']}: replay digest mismatch")


def seconds(ticks):
    return str((Decimal(ticks) / TICKRATE).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP))


def compact(value):
    return json.dumps(value, separators=(",", ":")) if value is not None else ""


def export_csv(routes, path):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="", encoding="utf-8-sig") as file:
        writer = csv.writer(file)
        writer.writerow([
            "map", "course", "mode", "tier", "bsp_bytes", "is_unordered", "split",
            "end_checkpoint", "landmark", "type", "start_tick", "end_tick", "duration_s",
            "elapsed_s", "poly_xyz", "direction", "hammer_id", "destination", "input_count",
            "marker_hits", "sample_count", "all_markers_in_order", "is_review_priority",
        ])
        for route in routes:
            sample = route["sample_check"]
            ends = [m for m in route["checkpoints"] if m["is_split_end"]]
            ends.append({"kind": "finish", "name": "Finish", "tick": route["run_ticks"]})
            start = 0
            for index, mark in enumerate(ends, 1):
                stop = mark["tick"]
                writer.writerow([
                    route["map"], route["course"], route["mode"], route["tier"],
                    route["bsp_bytes"], int(route["is_unordered"]), index, mark.get("number"),
                    mark["name"] or f"Checkpoint {mark['number']}", mark["kind"], start, stop,
                    seconds(stop - start), seconds(stop), compact(mark.get("poly")),
                    compact(mark.get("dir")), mark.get("hammer"), mark.get("destination"),
                    len(route["source_sha256"]), mark.get("sample_hits"), sample["total"],
                    sample["matched"] if sample["splits"] else "", int(route["is_review_priority"]),
                ])
                start = stop


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--csv", action="store_true", help="write .local/all-splits.csv")
    parser.add_argument("--replays", type=Path, help="verify replay hashes in all-routes.zip")
    args = parser.parse_args()
    routes = load_catalog()
    if args.replays:
        check_replays(routes, args.replays)
    if args.csv:
        export_csv(routes, CATALOG.parent / ".local" / "all-splits.csv")
    sections = sum(len(r["bounds"]) - 1 for r in routes)
    checkpoints = sum(len(r["checkpoints"]) for r in routes)
    print(f"{len(routes)} maps, {sections} timed sections, {checkpoints} checkpoints")


if __name__ == "__main__":
    main()
