"""Rebuild one anonymous, unranked GOKZ v2 replay from a catalog recipe.

Spans index the timed run at 128 Hz, excluding 256 lead-in and tail frames.
Preserve the first recording's lead-in and the last recording's tail.
The result is for offline review only. Never submit it as a run.
"""
import argparse
import hashlib
import json
import math
import operator
import struct
from pathlib import Path

import numpy as np
from numba import njit


ROOT = Path(__file__).resolve().parent
PREFIX = struct.pack("<IBB", 0x676F6B7A, 2, 0)
TAIL = struct.Struct("<iBBfffiiifBi")
FULL = (1 << 20) - 1
TP = 1 << 22
HZ, PAD, MAX_TICKS = 128, 256, 6_451_200
ALIAS = b"SYNTHETIC ROUTE - UNRANKED"


def _header(source):
    def take(n):
        data = stream.read(n)
        if len(data) != n:
            raise ValueError(f"{source.name}: truncated header")
        return data

    with source.open("rb") as stream:
        if take(6) != PREFIX:
            raise ValueError("expected GOKZ v2 run replay")
        take(take(1)[0])  # discard server version
        name = take(take(1)[0])
        size, _, _ = struct.unpack("<iii", take(12))
        take(take(1)[0])  # discard player alias
        _, mode, style, _, _, hz, count, _, _, seconds, course, _ = TAIL.unpack(take(TAIL.size))
        offset = stream.tell()
    if not 0 < len(name) < 64 or b"\0" in name or size <= 0:
        raise ValueError("invalid map")
    if mode > 3 or style != 0 or hz != HZ or not math.isfinite(seconds) or seconds < 0:
        raise ValueError("expected a 128 Hz normal-style GOKZ run")
    words, extra = divmod(source.stat().st_size - offset, 4)
    if extra or not 2 * PAD < count <= MAX_TICKS or not count <= words <= 20 * count:
        raise ValueError("invalid tick count or file length")
    return (name, size, mode, style, course), count, offset


@njit
def _collect(words, count, ranges, output):
    """Scan once per recording, even when spans overlap or run out of order."""
    state = np.zeros(20, dtype=np.uint32)
    floats = state.view(np.float32)
    active = np.empty(len(ranges), dtype=np.int64)
    cursor = pending = used = 0
    for tick in range(count):
        if cursor >= len(words):
            raise ValueError("truncated mask")
        mask = words[cursor]
        cursor += 1
        if not (mask & 1) or mask > FULL or (tick == 0 and mask != FULL):
            raise ValueError("invalid delta mask")
        for field in range(1, 20):
            if mask & (1 << field):
                if cursor >= len(words):
                    raise ValueError("truncated tick")
                state[field] = words[cursor]
                cursor += 1
                if 2 <= field <= 4 or 7 <= field <= 15 or field in (17, 18):
                    if not math.isfinite(floats[field]) or (7 <= field <= 12 and abs(floats[field]) > 1e6):
                        raise ValueError("invalid movement data")
        while pending < len(ranges) and ranges[pending, 0] == tick:
            active[used] = pending
            used += 1
            pending += 1
        k = 0
        while k < used:
            which = active[k]
            dst = ranges[which, 2] + tick - ranges[which, 0]
            for field in range(1, 20):
                output[dst, field] = state[field]
            if tick + 1 == ranges[which, 1]:
                used -= 1
                active[k] = active[used]
            else:
                k += 1
    if cursor != len(words) or used or pending != len(ranges):
        raise ValueError("inconsistent tick stream")


@njit
def _pack(ticks, start, stop):
    """Field zero is the delta mask. Compare the other 19 fields bit for bit."""
    buf = np.empty((stop - start) * 20, dtype=np.uint32)
    at = 0
    for i in range(start, stop):
        slot = at
        at += 1
        mask = 1
        for field in range(1, 20):
            if i == 0 or ticks[i, field] != ticks[i - 1, field]:
                mask |= 1 << field
                buf[at] = ticks[i, field]
                at += 1
        buf[slot] = mask
    return buf[:at]


def _smooth(ticks, joins):
    # Keep real teleports. Clear only a retained reset at a discontinuous
    # edit whose two retained positions already coincide within two units.
    data = ticks.view(np.float32)

    def distance(i):
        return np.linalg.norm(data[i, 7:10] - data[i - 1, 7:10])

    flags = ticks[:, 16]
    for i in joins:
        if flags[i] & TP and distance(i) <= 2:
            flags[i] &= np.uint32(0xFFFFFFFF ^ TP)

    # Mirror cut_replay_ticks.cpp's eased shortest-angle interpolation.
    # Clamp to the neighboring seam midpoints and never smooth across a
    # genuine TP or large unflagged displacement (e.g. a course transfer).
    radius = round(0.1 * HZ)
    for k, center in enumerate(joins):
        lo = max(PAD, center - radius)
        hi = min(len(ticks) - PAD - 1, center + radius)
        if k:
            lo = max(lo, (joins[k - 1] + center) // 2 + 1)
        if k + 1 < len(joins):
            hi = min(hi, (center + joins[k + 1]) // 2)
        for i in range(lo + 1, hi + 1):
            if flags[i] & TP or distance(i) > 25:
                if i > center:
                    hi = i - 1
                    break
                lo = i
        if lo >= center or hi <= lo + 1:
            continue
        a = data[lo, 10:12]
        delta = data[hi, 10:12] - a
        delta -= 360 * np.floor((delta + 180) / 360)
        u = np.arange(1, hi - lo, dtype=np.float32)[:, None] / (hi - lo)
        data[lo + 1:hi, 10:12] = a + u * u * (3 - 2 * u) * delta


def assemble(spans):
    """Expand source deltas, join spans and encode the new tick timeline."""
    if not np.little_endian:
        raise RuntimeError("expected a little-endian host")
    headers, plan, joins = {}, {}, []
    previous = None
    cursor = PAD
    for path, start, stop in spans:
        src = Path(path).resolve()
        start, stop = operator.index(start), operator.index(stop)
        if src not in headers:
            headers[src] = _header(src)
            plan[src] = []
        identity, count, _ = headers[src]
        if not 0 <= start < stop <= count - 2 * PAD:
            raise ValueError(f"{src.name}: span outside the trimmed timeline")
        if previous is None:
            common = identity
            plan[src].append((0, PAD, 0))
        elif identity != common:
            raise ValueError("cannot mix maps, BSP sizes, modes, styles or courses")
        elif previous != (src, start):
            joins.append(cursor)
        plan[src].append((start + PAD, stop + PAD, cursor))
        cursor += stop - start
        previous = (src, stop)
    if previous is None or cursor + PAD > MAX_TICKS:
        raise ValueError("empty or oversized route")
    plan[src].append((count - PAD, count, cursor))
    ticks = np.empty((cursor + PAD, 20), dtype=np.uint32)
    for src, ranges in plan.items():
        _, count, offset = headers[src]
        raw = np.fromfile(src, dtype="<u4", offset=offset)
        _collect(raw, count, np.asarray(sorted(ranges), dtype=np.int64), ticks)
        del raw
    _smooth(ticks, joins)
    teleports = int(np.count_nonzero(ticks[PAD:cursor, 16] & TP))
    duration = (cursor - PAD) / HZ
    name, size, mode, style, course = common
    # v2 has no competitive eligibility field. Use an unmistakable alias,
    # an invalid account, zero IP/time and neutral settings (knife and pistol).
    header = (PREFIX + bytes([len(b"offline-v2")]) + b"offline-v2"
              + bytes([len(name)]) + name + struct.pack("<iii", size, 0, 0)
              + bytes([len(ALIAS)]) + ALIAS
              + TAIL.pack(0, mode, style, 1.0, 0.022, HZ, len(ticks), 4, 42,
                          duration, course, teleports))
    encoded = bytearray(header)
    for start in range(0, len(ticks), 65536):
        encoded.extend(_pack(ticks, start, min(len(ticks), start + 65536)).tobytes())
    return encoded


def sources_by_hash(inputs, required):
    """Accept files in any order, or directories containing the originals."""
    missing = set(required)
    found = {}
    for entry in inputs:
        for path in entry.glob("*.replay") if entry.is_dir() else [entry]:
            with path.open("rb") as stream:
                digest = hashlib.file_digest(stream, "sha256").hexdigest()
            if digest in missing:
                found[digest] = path
                missing.remove(digest)
                if not missing:
                    return [found[key] for key in required]
    raise ValueError("missing source SHA-256 " + ", ".join(sorted(missing)))


def rebuild(route, inputs, output):
    if output.suffix.lower() != ".replay":
        raise ValueError("choose a .replay output path")
    for path in (output, output.with_suffix(".cutmeta")):
        if path.exists():
            raise FileExistsError(f"refusing to overwrite {path}")
    files = sources_by_hash(inputs, route["source_sha256"])
    data = assemble((files[i], start, stop) for i, start, stop in route["spans"])
    if hashlib.sha256(data).hexdigest() != route["sha256"]:
        raise ValueError("reconstructed replay does not match the catalog SHA-256")
    output.parent.mkdir(parents=True, exist_ok=True)
    with output.open("xb") as stream:
        stream.write(data)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("map", help="map name in catalog.json")
    parser.add_argument("sources", nargs="+", type=Path,
                        help="original .replay files or folders to scan without recursion")
    parser.add_argument("-o", "--output", type=Path,
                        help="new .replay path (default .local/<map>-canonical.replay)")
    args = parser.parse_args()
    catalog = json.loads((ROOT / "catalog.json").read_bytes())
    route = next((r for r in catalog["routes"] if r["map"] == args.map), None)
    if route is None:
        parser.error(f"unknown map {args.map}")
    output = args.output or ROOT / ".local" / Path(route["replay"]).name
    try:
        rebuild(route, args.sources, output)
    except (OSError, ValueError) as error:
        parser.error(str(error))
    print(f"Verified unranked replay {output}")


if __name__ == "__main__":
    main()
