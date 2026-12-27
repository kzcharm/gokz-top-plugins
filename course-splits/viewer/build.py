"""Rebuild the offline review page from the split catalog and trusted local media."""

import argparse
import json
from pathlib import Path
from zipfile import BadZipFile, ZipFile


HERE = Path(__file__).resolve().parent
CATALOG = HERE.parent / "catalog.json"
PREVIEW = HERE.parent / ".local" / "preview"


def page_entry(route):
    checks = route["sample_check"]
    marks = []
    for cp in route["checkpoints"]:
        center = [round(sum(axis) / len(axis)) for axis in zip(*cp["poly"])]
        marks.append(dict(name=cp["name"], kind=cp["kind"], point=center,
                          frame=cp["tick"], time=cp["tick"] / 128))
    entry = dict(
        id=route["id"], map=route["map"], tier=route["tier"], mode=route["mode"],
        duration=route["run_ticks"] / 128, ticks=route["run_ticks"],
        marks=marks, splits=checks["splits"], notes=route["notes"],
        unordered=route["is_unordered"], inputs=len(route["source_sha256"]),
        resets=route["resets"], isCurated=route["is_curated"],
        needsCheck=route["is_review_priority"], hits=checks["hits"], total=checks["total"],
        isShared=bool(checks["splits"] and checks["total"] > 1
                      and checks["matched"] == checks["total"]),
    )
    if "comparison" in route:
        other = route["comparison"]
        entry.update(otherMode=other["mode"], otherLabel=other["label"],
                     otherDuration=other["seconds"])
    return entry


def check_media(route, raw):
    # The JS wrapper lets the offline page load one map at a time over file://.
    prefix = f"window.receiveSplit({route['id']},".encode()
    if not raw.startswith(prefix) or not raw.endswith(b");"):
        raise ValueError(f"{route['map']}: unexpected preview file")
    data = json.loads(raw[len(prefix):-2])
    main, alternative = data["tracks"]
    ticks = {abs(point[3]) for point in main}
    points = route["checkpoints"]
    if (len(data["images"]) != 2 * len(points)
            or len(data["views"]) != len(points)
            or any(len(view["views"]) != 2 for view in data["views"])
            or any(cp["tick"] not in ticks for cp in points)
            or max(ticks) + 1 != route["run_ticks"]
            or bool(alternative) != ("comparison" in route)):
        raise ValueError(f"{route['map']}: media does not match the catalog")


def restore(archive, routes):
    """Import only the named media files. Keep the checked-in catalog authoritative."""
    with ZipFile(archive) as source:
        original = {r["id"]: r for r in json.loads(source.read("manifest.json"))["routes"]}
        for route in routes:
            old = original[route["id"]]
            if (old["map"] != route["map"] or old["sha256"] != route["sha256"]
                    or [p["poly"] for p in old["checkpoints"]]
                    != [p["poly"] for p in route["checkpoints"]]):
                raise ValueError(f"{route['map']}: different map, replay or marker geometry")
        (PREVIEW / "maps").mkdir(parents=True, exist_ok=True)
        for route in routes:
            filename = f"maps/{int(route['id'])}.js"
            target = PREVIEW / filename
            raw = source.read("all-maps/" + filename)
            check_media(route, raw)
            if target.exists():
                if target.read_bytes() != raw:
                    raise ValueError(f"Different media already present at {target}")
            else:
                target.write_bytes(raw)
    return PREVIEW


def build(path):
    catalog = json.loads(CATALOG.read_bytes())
    routes = catalog["routes"]
    if not routes or catalog["tickrate"] != 128:
        raise ValueError("Expected a nonempty 128 Hz split catalog")
    if path.is_dir():
        folder = path
        for route in routes:
            check_media(route, (folder / "maps" / f"{route['id']}.js").read_bytes())
    else:
        folder = restore(path, routes)

    entries = json.dumps([page_entry(r) for r in routes], separators=(",", ":"), allow_nan=False)
    template = (HERE / "review-template.html").read_text(encoding="utf-8")
    review = (HERE / "review.js").read_text(encoding="utf-8")
    route_js = (HERE / "route.js").read_text(encoding="utf-8")
    logic = review.replace("/*COURSE LOGIC*/", route_js)
    html = template.replace("<!--LOGIC-->", logic).replace("<!--CATALOG-->", entries.replace("<", r"\u003c"))
    output = folder / "index.html"
    output.write_text(html, encoding="utf-8")
    print(f"{len(routes)} maps in {output.resolve()}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("media", type=Path, help=(
        "An extracted all-maps folder to refresh in place, or all-map-preview.zip "
        "to restore into course-splits/.local/preview"
    ))
    args = parser.parse_args()
    try:
        build(args.media)
    except (OSError, BadZipFile, KeyError, ValueError, TypeError, IndexError) as error:
        parser.error(str(error))
