# gokz-top-plugins

SourceMod plugins for integrating a GOKZ server with [GOKZ.TOP](https://gokz.top).

## Plugins

| Plugin | Purpose |
| --- | --- |
| `gokz-top-core` | Provides shared API access, authentication, and HTTP utilities for the other plugins. |
| `gokz-top-records` | Uploads completed runs and their replays to GOKZ.TOP, with persistent queues and retries. |
| `gokz-top-replays` | Uploads eligible jumpstat replay files recorded on the server. |
| `gokz-top-board` | Shows player stats and course records while holding Tab. |
| `gokz-top-profile` | Displays player profiles, ranks, ratings, tags, and scoreboard levels. |
| `gokz-top-reviews` | Lets players rate maps and browse map comments in-game. |
| `gokz-top-servers` | Publishes live server status, including the current map, players, and performance metrics. |
| `gokz-top-ljroom` | Lets players teleport to detected long-jump blocks on the current map. |
| `gokz-top-web-bridge` (optional) | Connects browser players to the native server through mirror bots and shared chat. |

## Jump replay uploads

Version 0.5.0 queues new jump replays and PB reports in files. It requires
SteamWorks and uses neither a custom filesystem extension nor SQLite for
uploads. The separate run-record uploader is unchanged.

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

Use `sm_topreplays_status` to check the source (`save` or `PB`), configuration,
worker activity and accepted/rejected totals since this instance loaded.
`sm_topreplays_retry` retries exhausted and authentication failures only.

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

Install `gokz-top-board.smx` and `translations/kz_ui.phrases.txt` alongside `gokz-top-core`. The board works with the stock client. The progress plugin and local jump database are optional. The AXE PostgreSQL backend supplies saved local jump distances. The board also listens for new local jump PBs. Updating `gokz-top-records` enables immediate PB refresh after an accepted submission.

When upgrading the development example, unload `kz_ui` and move `plugins/kz_ui.smx` into `plugins/disabled/` before loading `gokz-top-board`.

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
