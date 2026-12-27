# gokz-top-plugins

SourceMod plugins for integrating a GOKZ server with [GOKZ.TOP](https://gokz.top).

## Plugins

| Plugin | Purpose |
| --- | --- |
| `gokz-top-core` | Provides shared API access, authentication, and HTTP utilities for the other plugins. |
| `gokz-top-records` | Uploads completed runs and their replays to GOKZ.TOP, with persistent queues and retries. |
| [`gokz-top-splits`](course-splits/README.md) (optional) | Syncs main-course layouts, compares sections with the player's site PB and supplies split arrivals to the records uploader. |
| `gokz-top-jumpstats` | Reports jump PBs and uploads eligible jump replays. |
| `gokz-top-profile` | Displays profiles, ratings, ranks, tags, scoreboard levels and the Tab overlay. |
| `gokz-top-maps` | Provides map reviews, comments and long-jump practice rooms. |
| `gokz-top-servers` | Publishes server status, players and performance metrics independently. |
| `gokz-top-web-bridge` (optional) | Connects browser players to the native server through mirror bots and shared chat. |

## Installing and upgrading

The full and upgrade packages include six required plugins and the optional
[course splits plugin](course-splits/README.md). To install splits, copy
`gokz-top-splits.smx`, its translations and all three WAV files from
`sound/gokz-top/splits/` into their matching game directories. Mirror
`marker_v1.wav` (Timing Pip), `wood_tap_v1.wav` (Wood Tap) and
`glass_tick_v1.wav` (Glass Tick) on your FastDL server if you use one.
Marker sounds are off by default for each player.

The Linux upgrade script installs splits when its binary is present in the
extracted package. To skip it, omit `gokz-top-splits.smx` from the package.
An existing splits installation stays in place. The script archives replaced
split binaries and sounds with the other changed plugins.

Back up your plugins and data. For a coordinated upgrade, stop all instances
sharing the installation. Upload all six required binaries and any changed translations
and materials before starting core. Core moves the old `gokz-top-board`,
`gokz-top-ljroom`, `gokz-top-reviews` and `gokz-top-replays` binaries into
a new `plugins/disabled/upgrade-*` directory and unloads them on that instance.
Other running instances keep their loaded code until reloaded or restarted.
The Linux upgrade script can also archive the files offline. Keep the original GOKZ recorder
`gokz-replays.smx`. The profile plugin still disables the original GOKZ profile.

### Configuration migration

Keep `cfg/sourcemod/gokz-top/` when upgrading. Start one instance first.
Core imports recognized public ConVars from the old `gokz-top-*.cfg` files
in that directory into `settings.cfg` before making API requests. Existing
active assignments win, including zero and empty values. The last active
assignment for a name in a file wins. Comments do not count as overrides.
The old files remain available for rollback and are no longer executed.
Keep credentials in `apikey.cfg`. The importer neither reads that file nor
copies the API key. The optional web bridge keeps its separate configuration.

After the first import, edit only `settings.cfg`. Use one ConVar and quoted
value per line. Use `sm_topstatus reload` to apply edits. The completion
comment prevents repeat imports, even after removing a setting. If a failed
startup left a `.settings-import` directory, stop the instances sharing the
directory, check permissions and remove the empty lock directory before retrying.

### Upload queues and diagnostics

The uploaders start with file queues and ignore old SQLite tasks. Old
databases remain untouched. Existing file-based jump jobs keep their data
directory. Both queues use a kind byte, a 16-bit API URL length, the URL and
a type-specific payload. Run jobs use `data/gokz-top-records/v2-<hostport>` and require unique
ports in a shared tree. Keep that folder across restarts. Files are flushed
before publication, but sudden power loss can still lose recent writes.

Use `sm_topstatus` in the server console or as root. The subcommands are
`doctor`, `http`, `perf`, `queue`, `retry`, `reload` and `rooms`. The `rooms` subcommand replaces `sm_ljreload` and `sm_reloadlj`.
Retry resumes paused
jump jobs and rejected or authentication-blocked run jobs. Reload reads
the API key and `cfg/sourcemod/gokz-top/settings.cfg`.
Statistics are cached for the map session. Changes on other servers may
appear on the next map. Hibernation pauses reporting and upload dispatch.

The API base URL may include a path prefix and a trailing `/v1`. Each route
selects its own version, including `/v0` map filters. Keep the configured URL
stable while draining queues. Changing it starts new player sessions, clears
map review state and cancels retries for the previous API. Reloading a missing
API key registers connected players whose registration could not start.
Player heartbeats begin after the API confirms registration.

### Run uploads

Ordinary runs must start with an authenticated server ID. If Steam disconnects
before the finish, the uploader saves the run under the original ID and waits
for matching authentication. After a restart, jobs paused for authentication
retry once with the first matching credentials. Cached map exclusions expire
after a minute. A saved exclusion needs fresh confirmation after a restart
before the uploader can discard a finish.

Keep the recorder's UUID files in place. The uploader uses them directly and
saves private copies of stock replays whose filenames can be reused or deleted.
The copies live beside their jobs in the port-specific queue and are removed
when the jobs retire. If a replay is missing, checks back off from 30 seconds
to 15 minutes. A matching save notification wakes the job immediately.

## Jump replay uploads

PB reports are independent of replay eligibility. A replay must exceed 280.0000
units and rank 1–10 for that player, mode and jump type according to the API.
When one landing sets a regular and a block PB, report both but prefer the block
file for the single replay. Reports use the selected replay's timestamp.

Above the cutoff, the uploader briefly holds matching notifications in memory
for up to nine seconds while waiting for the recorder. It flushes pending
landings on plugin unload. A crash during that window can lose those events.

- On AXEKZ, update `gokz-replays.smx` with the uploader. The recorder signals
  `GOKZ_RP_OnJumpReplaySaved` after closing a UUID file. Keep that file in
  place until its upload completes. The uploader never deletes it.
- On official GOKZ, keep the stock recorder. The uploader checks the expected
  normal-style PB file up to three times after the database notification.
  It saves a private copy for retries because the next PB can replace the file.
  A file that is missing or overwritten before capture can be missed.
- Saves made while the uploader is unavailable are not backfilled.

Each outstanding job has a small file under `data/gokz-top-replays/queue/`.
Workers check up to eight directory entries per tick of the half-second
upload timer. An idle instance checks for shared work every 30 seconds.
New saves wake the local worker. Workers never scan the replay archive.
Shared instances must share the queue and replay paths on a local filesystem
with exclusive directory creation and atomic renames. A lock directory protects each job
while it changes state. Workers can clear abandoned locks after 60 seconds.
The worker that claims a job owns it until completion or expiry. A crash
after the API accepts an upload can cause a retry. Terminal jobs are removed.

Use `sm_topstatus queue` to check the source (`save` or `PB`), configuration,
worker activity and accepted/rejected totals since this instance loaded.
`sm_topstatus retry` retries exhausted and authentication failures only.

### Upgrading from a SQLite queue

Stop all uploaders sharing the directory before upgrading. To preserve
unfinished uploads, run this once as the server user from this repository
before starting the new version. Skip it on fresh installs and empty queues.

```sh
python3 scripts/migrate-jump-queue.py /path/to/addons/sourcemod/data
```

The offline converter leaves the database and old snapshots intact. If it
reports missing files, restore them and rerun before starting any worker.
The plugin does not read the old database. Retire `gokz_top_replay_fs.ext.so`
during a planned shutdown once no instance needs it.

### Jump reports

The uploader also queues normal-style PB measurements from the GOKZ local
database callback independently of replay files. Install the backend with
`POST /v1/jumpstats/report` first. The uploader matches callbacks to the
last eight landings per player within 60 seconds. Unmatched callbacks leave
the regular replay upload path intact. A server without the local database
plugin continues to use replay uploads alone.

## Player scoreboard

Use `!tabinfo` to toggle the overlay. Your preference is saved across reconnects. Hold Tab for your player card or the card of the runner you are watching. AXE replay bots use the recorded runner’s SteamID from the replay spawn event. Free camera shows your own card. An active run appears below the scoreboard with the configured GOKZ timer format, teleports and optional route progress. The card shows the public scaled rating, global and regional ranks, best ordinary LJ distance, course tier, NUB WR and both course PBs. The NUB line includes the saved teleport count when positive. PB ranks and totals use GOKZ.TOP leaderboard categories. NKZ uses the site's overall ranking scope and its own LJ mode.

Install `gokz-top-profile.smx` and `translations/kz_ui.phrases.txt` alongside `gokz-top-core`. The board works with the stock client. The progress plugin and local jump database are optional. The AXE PostgreSQL backend supplies saved local jump distances. The board also listens for new local jump PBs. Updating `gokz-top-records` enables immediate PB refresh after an accepted submission.

When upgrading the development example, unload `kz_ui` and move `plugins/kz_ui.smx` into `plugins/disabled/` before loading `gokz-top-profile`.

## Requirements

- SourceMod 1.11+
- SteamWorks extension
- Existing GOKZ installation
- A GOKZ.TOP server group API key

The optional web bridge additionally needs REST in Pawn for JSON, SDKHooks and
basecomm. Version 0.7.1 uses SteamWorks for HTTP, including disable notifications;
it does not call REST in Pawn's HTTP client. Install this plugin separately from
normal release packages and opt in per server. `sm_webbridge_status` reports the
transport and last HTTP result. SteamWorks follows redirects with custom headers;
use only trusted canonical HTTPS exchange URLs and trusted redirect destinations.
Version 0.8.0 waits for an authenticated browser join before capturing native
players or forwarding chat. Empty rooms keep one lightweight waiting request,
renewed about every 20 seconds, so discovery stays available. The last browser
departure stops movement work and returns the plugin to waiting.

## Release checks

CI checks the pinned SourceMod compiler and REST in Pawn headers against their
SHA-256 digests before extraction. It compiles the six required plugins, splits,
the optional bridge and all [SourcePawn test probes](tests/README.md). Both
packages include the seven server plugins, split translations and all three marker sounds.
The bridge and test probes are built separately. Tag creation and publication
run after the build, package checks and offline tests succeed.

## Apply For An API Key

API keys are issued per server group on GOKZ.TOP.

1. Sign in to [gokz.top](https://gokz.top).
2. Open [Admin Servers](https://gokz.top/admin/servers).
3. Open the `Server Group` tab.
4. Create a group for your community, or select an existing group you own.
5. Copy the API key from the `API Key` column.
6. Assign your GlobalAPI or public server rows to the same group.

## Configure The API Key

After `gokz-top-core` starts once, it creates:

```text
cfg/sourcemod/gokz-top/apikey.cfg
```

Paste your server group API key there:

```cfg
paste-your-server-group-api-key-here
```

Reload the API key or restart the server:

```cfg
gokz_top_reload_api_key
```
