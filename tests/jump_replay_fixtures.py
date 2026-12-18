"""Generate synthetic fixtures for jump_replays.sp on a dedicated test server."""
import argparse
import base64
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlsplit
from pathlib import Path

# Synthetic account 12345, kz_test_jump; no production player data.
FIXTURE = "emtvZwICBTEuMC4wDGt6X3Rlc3RfanVtcHsAAAAAAAAAQPVFZgtKdW1wIFJ1bm5lcjkwAAACAAAAwD9YObQ8AAAAQwUAAAAAAAAAAAAAAADJ5oxDBAEAAAMAAEhCzQyKQwAASEM5AQAA/P8BAAAA4UMAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIEEAAAAAAADIQgAAAAAAAAAAAAEEAPz/AQAAAOFDAADhQwAAAAAKAAAAAAAAAAAAgD8AAAAAAACAPwAAAAAAAKBBAAAAAAAAFkMAAAAAAAAgQQABAAD8/wEAAADhQwAA4cMAAAAA8v///wAAAAAAAEBAAACAPwAAAEAAAAAAAABwQQAAAAAAAAJDAACgQQAAoEAAEAAA/P8BAAAA4UMAAOFDAAAAABQAAAAAAAAAAADAQAAAgD8AAIA/AAAAAAAAyEEAAAAAAABIQwAAAAAAAKDAgCAAAPz/AQAAAOFDAADhQwAAAAAYAAAAAAAAAAAAIEEAAABAAAAAAAAAAAAAAAxCAAAAAAAANEMAAAAAAACgwYAABAA="
UNSUPPORTED = "emtvZwICBTEuMC4wDGt6X3Rlc3RfanVtcHsAAAAAAAAAQPVFZgtKdW1wIFJ1bm5lcjkwAAACAQAAwD9YObQ8AAAAQwUAAAAAAAAAAAAAAADJ5oxDBAEAAAMAAEhCzQyKQwAASEM5AQAA/P8BAAAA4UMAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIEEAAAAAAADIQgAAAAAAAAAAAAEEAPz/AQAAAOFDAADhQwAAAAAKAAAAAAAAAAAAgD8AAAAAAACAPwAAAAAAAKBBAAAAAAAAFkMAAAAAAAAgQQABAAD8/wEAAADhQwAA4cMAAAAA8v///wAAAAAAAEBAAACAPwAAAEAAAAAAAABwQQAAAAAAAAJDAACgQQAAoEAAEAAA/P8BAAAA4UMAAOFDAAAAABQAAAAAAAAAAADAQAAAgD8AAIA/AAAAAAAAyEEAAAAAAABIQwAAAAAAAKDAgCAAAPz/AQAAAOFDAADhQwAAAAAYAAAAAAAAAAAAIEEAAABAAAAAAAAAAAAAAAxCAAAAAAAANEMAAAAAAACgwYAABAA="
LEGACY = "emtvZwICBTEuMC4wDGt6X3Rlc3RfanVtcHsAAAAAAAAAQPVFZgtKdW1wIFJ1bm5lcjkwAAAAAAAAwD9YObQ8AAAAQwUAAAAAAAAAAAAAAADJ5oxDBAEAAAMAAEhCzQyKQwAASEM5AQAA/P8BAAAA4UMAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIEEAAAAAAADIQgAAAAAAAAAAAAEEAPz/AQAAAOFDAADhQwAAAAAKAAAAAAAAAAAAgD8AAAAAAACAPwAAAAAAAKBBAAAAAAAAFkMAAAAAAAAgQQABAAD8/wEAAADhQwAA4cMAAAAA8v///wAAAAAAAEBAAACAPwAAAEAAAAAAAABwQQAAAAAAAAJDAACgQQAAoEAAEAAA/P8BAAAA4UMAAOFDAAAAABQAAAAAAAAAAADAQAAAgD8AAIA/AAAAAAAAyEEAAAAAAABIQwAAAAAAAKDAgCAAAPz/AQAAAOFDAADhQwAAAAAYAAAAAAAAAAAAIEEAAABAAAAAAAAAAAAAAAxCAAAAAAAANEMAAAAAAACgwYAABAA="

parser = argparse.ArgumentParser(__doc__)
parser.add_argument("root", type=Path, help="Dedicated test server's addons/sourcemod/data directory")
parser.add_argument("--http", action="store_true", help="Also serve the optional loopback transport test")
args = parser.parse_args()
root = args.root / "gokz-top-replays-tests"
root.mkdir(parents=True, exist_ok=True)
uuid = "018f0000-0000-7000-8000-000000000001"
for name, content in [(uuid + ".replay", FIXTURE), ("unsupported.replay", UNSUPPORTED),
                      ("12345/blocks/0_260_VNL_NRM.replay", LEGACY)]:
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(base64.b64decode(content))

if not args.http:
    print("Synthetic replay fixtures ready")
    raise SystemExit

seen = set()
attempts = []


class Receiver(BaseHTTPRequestHandler):
    def respond(self, status, body=b""):
        self.send_response(status)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        url = urlsplit(self.path)
        params = parse_qs(url.query)
        assert url.path == "/v1/jumpstats/replay-eligibility"
        assert params["player_steamid64"] == ["76561197960278073"]
        assert params["distance"] == ["281.8030"]
        assert params["type"] == ["LJ"]
        attempts.append(params["mode"][0])
        if len(attempts) == 1:
            return self.respond(503)
        self.respond(200, b'{"eligible": true, "rank": 10}')

    def do_POST(self):
        assert self.path == "/v1/jumpstats/replay"
        data = self.rfile.read(int(self.headers["Content-Length"]))
        # Timestamp is set on the server when simulating the official PB save.
        assert data[:33] + data[37:] in [
            raw[:33] + raw[37:] for raw in map(base64.b64decode, (FIXTURE, LEGACY))
        ]
        mode = {0: "VNL", 2: "KZT"}[data[53]]
        assert mode not in seen
        seen.add(mode)
        self.respond(201)


with HTTPServer(("127.0.0.1", 18094), Receiver) as server:
    deadline = time.monotonic() + 100
    print("Ready for jump_replays.smx", flush=True)
    while len(seen) < 2:
        server.timeout = deadline - time.monotonic()
        if server.timeout <= 0:
            raise TimeoutError("Missing test request")
        server.handle_request()
assert len(attempts) == 3 and set(attempts) == seen
print("PASS: both replay bodies and retry verified")
