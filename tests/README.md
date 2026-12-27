# SourceMod regression probes

CI compiles each `.sp` file in this directory and the second `staging_queue.sp`
variant with `TEST_JUMP=1`. It runs the Python upgrade, jump queue, split
storage and layout export tests.
The SourcePawn probes are separate from release packages and need their own
runtime checks. Use only a dedicated test instance for in-game checks.

## Shared helpers, profiles and reviews

Compile these probes with the project includes, scripting directory and
SourceMod headers. Unload each after it prints its pass line.

- `api_helpers.sp` checks both API versions, route lengths, trailing slashes
  and positive and negative UTC offsets. Expect `[api-helpers-test] PASS assertions=15`.
- `profile_requests.sp` simulates refused and failed refreshes, deduplication,
  changing targets and reusing a client slot. Expect `[profile-requests-test] PASS`.
- `reviews.sp` needs the reviews translations and SteamWorks. It replaces
  network sends and uses synthetic players. It checks rapid ratings, edits
  during submission, failure recovery and stale responses after a map or API
  change. Expect `[reviews-test] PASS assertions=12`.

## Server heartbeat authentication and map changes

Compile `heartbeat_auth.sp` with the same include paths as `gokz-top-servers.sp`.
Load it on an empty, Steam-connected csgotest instance with status reporting
enabled. Compare the printed engine SteamID64 with the persistent game server
account in `status`. Expect `[heartbeat-auth-test] PASS`, then unload and remove
the probe. It captures outgoing JSON and warnings while simulating missing
authentication, reconnects, map transitions, delayed GlobalAPI initialization,
refresh throttling and the 16,383-byte payload limit.

For dual-AppID testing, confirm the validator is ready and the engine has
assigned its persistent ID. Check the staging server feed across a map change
and several heartbeat intervals for any return to the previous map.

## Web bridge SteamWorks transport

Compile `web_bridge_http.sp` with the optional bridge's include paths. Run
`python3 tests/web_bridge_http_fixture.py` on B-csgotest, then load the probe there
only. The fixture listens on loopback port 18093 and uses dummy credentials.
Expect `[web-bridge-http-test] PASS assertions=38 callbacks=9`, then unload/remove
the probe and stop the fixture. It exercises the production HTTP helper against
success, 503, empty responses, reset connections, timeout, a 150 KiB UTF-8 body,
stale map/config epochs, disable notifications, recovery, redirects and a waiting
response beyond the normal three-second active deadline. SteamWorks
follows redirects with custom headers; configured exchange URLs and their redirect
destinations must remain trusted. A separate real staging room smoke must check
bot movement, spectator/CT transitions and shared chat before production rollout.
Also leave B-csgotest empty for at least 25 seconds: `active=0 waiting=1` must
remain discoverable and pose counters must stay unchanged. A browser join must
wake it, and leaving must stop capture and return it to waiting.

## Ban enforcement and shared JSON strings

Compile `ban_enforcement.sp` with the same include paths as `gokz-top-core.sp`
and load it on csgotest. It includes the production core and captures kicks for
synthetic clients without creating sessions, HTTP requests, timers, or players.
Expect `[ban-enforcement-test] PASS assertions=36`, then unload and remove the probe.

Checks cover exact-fit session UUIDs, short/empty/escaped strings, oversized and
malformed values, active-ban kicks, the API kick message, session cleanup, stale
responses, unbanned players, explicit no-kick responses, disconnected clients,
registration after key reload, delayed registration confirmation, heartbeat
ordering, and stale retries and responses after an API change.

## Settings migration

Compile `settings_migration.sp` and load it on the empty development server.
It uses a private data directory, checks overrides, empty values, comments,
multi-command lines, credential exclusion and repeated imports, then removes
its fixtures. Look for `[settings-migration-test] PASS` and unload the probe.

## Plugin deployment

Run `python3 tests/test_deploy_upgrade.py` on Linux with rsync. It verifies
that an extension-free upgrade preserves a previously installed library and
configuration, and that a missing uploader prevents installation.

## Web bridge avatar identities

Compile and load `web_bridge_identity.sp` on csgotest. Its production identity
helpers must pass 353 assertions for Steam account bounds and restoring only
identity fields. `sm_bridge_identity_test STEAMID64` creates one isolated bot and
checks its client-visible identity against native account presence, including
spectators, while asserting server authentication remains `BOT`. Repeat before
and after the native player disconnects/reconnects to verify the same bot changes
identity. Unload and remove the probe afterward; unloading removes its bot.

## Record filter queue gates

Compile `record_filters.sp` with the records plugin's include paths and load it
on a dedicated csgotest server. It uses its own file queue and
stubs HTTP creation, so no finishes or metadata requests leave the probe. Expect
`[record-filters-test] PASS assertions=82`, then unload and remove the probe.

The checks cover exact map/course/128-tick filters, wildcard rejection, all four
modes, NKZ/KZT sharing, NUB/PRO eligibility, persisted caches, malformed responses,
API environment isolation, unknown-filter waits, skipping new unsupported jobs,
pruning old rejected jobs before upload, private-spool cleanup, acknowledged-job
preservation, stale positive and negative filters, versioned base URLs,
authentication recovery before and after key loading, and delayed replay saves.

The records plugin stores filter snapshots under its port-specific queue directory.
The probe uses a separate directory.

## Staging queue validation

Compile `staging_queue.sp` once without flags for records and once with
`TEST_JUMP=1` for jump reports. Load one at a time on empty csgotest with
both global plugins disabled. Each variant checks the staging URL and uses
a new private queue. Expect HTTP 418 or 422 for the intentionally incomplete payloads.
Check the record remains rejected and the invalid jump job is retired.
Unload each probe after the callback. These checks do not submit valid scores.

## PB announcements

Compile `pb_announcements.sp` with the same project and SourceMod include paths as
`gokz-top-core.sp`, then load it on a dedicated test server with the normal
gokz.top dependencies installed. It exercises production PB handlers with
synthetic API responses and captures chat output without creating players, runs,
timers, or HTTP writes. Successful execution logs
`[pb-announcements-test] PASS assertions=65`. Unload and remove the probe afterward.

The checks cover slower finishes, PB improvements and point gains, matching PB
dates, stale ingestion responses, delayed acknowledgements, ties, first records,
one-millisecond improvements, out-of-order responses, authoritative fallbacks,
all four modes and both record types, NKZ/KZT scope sharing, superseded finishes,
disconnect/map cancellation, API environment changes and display precision
at hundredth, minute and hour boundaries.

## Jump replay uploader

Run `python3 tests/test_jump_queue.py` to test offline migration, recovery
after a missing snapshot and two workers competing for the same file.

On a dedicated development server, run
`python tests/jump_replay_fixtures.py /path/to/addons/sourcemod/data`.
Compile `tests/jump_replays.sp` with the uploader's includes and load it once.
Look for `[jump-replays-test] PASS` in the SourceMod log. Unload the probe and
remove its binary. Regenerate the fixtures before repeating the test.

The probe uses a private `gokz-top-replays-tests` directory. It submits
duplicate UUID events, simulates a late stock PB save and overwrite, checks
snapshot cleanup and exercises report persistence, claim expiry, stale
completion and retry states, including retention of the private copy after an
HTTP 408 timeout. It prepares real SteamWorks requests with
dummy credentials and simulates HTTP responses by default. To exercise the
network on hosts that allow SteamWorks loopback requests, append `--http`
to the fixture command and compile with `JUMP_TEST_HTTP=1`. The receiver on
127.0.0.1:18094 verifies both replay bodies and returns a single 503 before
accepting the uploads. No production endpoint or player is used.

## Record precision

`record_precision.sp` tests the records plugin against GlobalAPI float serialization,
including the 268.601989 ->268.601 boundary, and verifies that `record_id` wakes a
completed private file job for reconciliation. Compile and load on the dedicated
test server only; it makes no HTTP requests and never submits a run.

## Relay record consumer

Compile `relay_records.sp` with the records plugin's include paths and load it on
`csgotest`. It uses a private file queue, stubs HTTP and relay
acknowledgements, and creates no game runs or public records. Expect
`[relay-records-test] PASS assertions=62`; unload/remove the probe afterward.

It checks the relay v1/v2 completion contracts, UUIDv7/NUB/PRO classification, exact
millisecond serialization, zero-TP queueing through PRO-only filters, cumulative anticheat evidence, malformed and legacy
evidence rejection, optional dependency absence, UUID replay correlation and
direct UUID paths without copies, missing-source and legacy-spool recovery,
private copies of temporary and reusable stock replays, Workshop paths,
millisecond matching, durable completion/rejection receipts, reload-safe
redelivery, conflicting identities, and database/queue failures without premature
acknowledgements. The filter and precision probes additionally cover preserving
retry/replay acknowledgements and excluding relay jobs from GlobalAPI matching.

These probes do not prove checkpoint restoration or replay continuity. Validate
those with the AXEKZ relay producer: save/resume ground and ladder checkpoints,
repeat reconnects, finish, observe one local record and one gokz.top record, and
verify a fresh run retains its ordinary submission behavior. Test actual settings,
anticheat and unauthorized-manipulation failures across segments. API v2 must keep the core timer valid and finish through real core end hooks,
with no GlobalAPI record-create request.

## Relay readiness and stop-save ordering

`relay_lifecycle.sp` exercises production validation and relay callbacks with
synthetic clients, cvar replies and private test cvars. It makes no HTTP requests
or player changes. Compile/load on `csgotest`; expect
`[relay-lifecycle-test] PASS assertions=55`, then unload/remove the probe.

Checks include unresolved/in-flight/failed setting queries, known invalid values,
stale-connection replies, both stop listener orders, real core validity and genuine invalidation,
late sticky failures, UUID/serial/tick isolation, new-run/disconnect cleanup,
resume eligibility restoration, no requalification after invalid values, and
empty-evidence preservation. The producer must bound its pre-claim readiness wait
to five seconds and retain the save when queries remain unresolved.

Cross-server checks cover A -> B -> C continuation, a stable UUID and finishing
server identity in the upload payload, preservation of earlier anticheat failures,
API-environment isolation, and missing source/destination server identities.

The v2 lifecycle probe also checks internal real-start suppression, archived
failures, both normal post-end listener orders without duplicate jobs, missing or
mismatched evidence, old/missing runtime API refusal for live eligibility, legacy
snapshot migration, authentication at run start and ordinary finishes during a
Steam outage. Completion tests
cover retained pending v1 processing as well as strict v2 evidence matching.

Record probes rename included production forwards so live relay/core/replay and
GlobalAPI events cannot enter their synthetic fixtures. Keep probes unloaded
outside their own checks, and remove their binaries before gameplay validation.

## Record HTTP timeout and recovery

Compile `record_http.sp` with the records plugin include paths and load it only
on csgotest with a localhost fixture on port 18092. The fixture must receive
PUT bodies and return `{"available":true}` after 65 seconds. The probe uses
its own file queue and a synthetic 1 KiB replay; it makes no API/game writes.
It first verifies the former 60-second deadline leaves the file/job retryable,
then retries with 900 seconds and requires a durable replay acknowledgement.
Expect `[record-http-test] PASS`; unload/remove the probe and fixture afterward.

`record_retries.sp` exercises the real HTTP completion handler with a private
file queue and no network requests. It verifies 404 retries in every upload
phase,408/429/503/network failures,Retry-After,authentication pauses,permanent
conflict/validation rejection,and preservation of canonical IDs and spool paths.
The split fixture also verifies the optional fields survive queue round trips,
retries and capacity limits. Expect `[record-retries-test] PASS assertions=85`.

## Course splits

Run `python3 tests/test_split_storage.py` and `python3 tests/test_split_export.py`
offline. The tests use temporary BSPs and SQLite databases, including JSONB
where available.

Compile `split_sync.sp` with the project and SourceMod includes. On a dedicated
test instance with GOKZ, load it separately and look for
`[split-sync-test] PASS assertions=30`, then unload it. It checks the three
time and delta formats, HUD colours, missing intervals and rounding. Embedded
fixtures cover BSP selection, disabled overrides, finish-only layouts, sparse
uploads, invalid arrivals, the shared KZT/NKZ leaderboard and historical PB
compatibility. Game and network callbacks are isolated from the real plugins.
