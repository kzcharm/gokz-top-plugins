# GOKZ.TOP course splits

This directory holds the editable main-course catalog, offline review tools and an exporter for the [GOKZ.TOP splits plugin](../addons/sourcemod/scripting/gokz-top-splits.sp). The plugin can read published layouts from the GOKZ.TOP API or use local exports. Replay recordings and review media are unnecessary for timing.

## Saved review

[The catalog](catalog.json) preserves the final main-course layouts, including the review corrections. The first 35 courses have individually authored notes. The other 955 are drafts based on map geometry and replay movement. Treat every layout as a proposal until it has been checked in game.

| December 2026 snapshot | Count |
| --- | ---: |
| Main courses | 990 |
| Timed sections including the finish | 5,145 |
| Timed intermediate markers | 4,155 |
| Practice-only checkpoints | 439 |
| Two-source reference routes | 940 |
| Single-source fallbacks | 50 |
| Routes with retained checkpoint resets | 79 |

The viewer's **Check route** filter selects 318 maps with missed markers, divergent paths, a single source or retained resets. Of the 983 courses with timed intermediate markers, 746 matched every sampled run in order. Some of the same recordings informed authoring. These counts describe the sample bank and cannot establish that every valid line is covered.

## Use the tools

Run the following commands from `course-splits/` with Python 3.11 or later. The catalog and viewer tools use the standard library.

```sh
python catalog.py
python catalog.py --csv
```

The first command checks marker order, geometry, sample counts, section bounds and replay recipes. The second also writes `.local/all-splits.csv` with one row per timed section. Keep recordings, BSPs, review archives and generated files under `.local/`. Git contains one editable catalog, so the CSV and preview can be regenerated without maintaining duplicate definitions.

### Visual review

The camera images and replay paths are in the separate **all-map-preview.zip** archive. Use only trusted media because the offline viewer loads local JavaScript files. Place the original archive in `.local/` or supply its actual path.

```sh
python viewer/build.py .local/all-map-preview.zip
```

Open `.local/preview/index.html` in a browser. After editing labels or timing assignments, run `python viewer/build.py .local/preview` to refresh the page in place. The builder also accepts an existing extracted `all-maps` folder and rewrites its index. Moving a marker or changing a route requires matching new media. The builder reuses rendered views and does not render BSPs.

Use **/** to search, **J/K** to change maps, **[ / ]** to change sections and the arrow keys to visit checkpoints. **V** switches camera, **T** opens the route and **F** flags a checkpoint. Flags live in browser storage. Use **Copy review list** to share them. Nine maps have an alternate trace.

### Reference replays

To check the separate **all-routes.zip** archive against the catalog, run the following command.

```sh
python catalog.py --replays .local/all-routes.zip
```

To reconstruct a route, supply the original GOKZ v2 recordings. The synthetic replay archive contains the outputs only. The optional assembler requires NumPy and Numba on a little-endian host.

```sh
python -m pip install numpy numba
python replay.py kz_beginnerblock_go .local/originals/kz_beginnerblock_go
```

The assembler accepts individual files or directories, scans each directory without recursion, matches each source by SHA-256 and verifies the result before writing `.local/kz_beginnerblock_go-canonical.replay`. Use `-o` for another new output path. The reconstructed replay has an anonymous, unranked header. Keep it out of competitive uploads, PB tables and record directories.

## Reading a layout

- Identify a route by `map`, `course`, `mode` and map revision. The current snapshot covers course 0. `id` is a local viewer key. `bsp_bytes` is a preliminary compatibility check. A size match alone cannot identify a BSP revision.
- `checkpoints` are numbered from one. Every point has a reference `tick`, a `kind` and a polygon `poly` in Source world coordinates. Only `is_split_end` points divide the clock. Practice markers remain visible for navigation.
- `bounds` starts at zero, includes the timed checkpoint ticks and ends at `run_ticks`. Each interval is half-open. Divide the difference of adjacent ticks by 128 to get seconds. The finish is implicit. Reference times describe an example run and never trigger live splits.
- `sample_check.splits` and `hits` align with the timed checkpoint numbers and their sample counts. `matched` counts complete ordered matches. `is_exact` records the offline check against the reference. Running `catalog.py` checks internal consistency without replaying those original movement tests.
- `spans` contains triples of source index, inclusive start and exclusive end. The index selects a digest in `source_sha256`. Source ticks exclude the 256-frame lead-in and tail. `sha256` identifies the assembled replay. Optional `comparison` data describes the alternate trace.

| Marker | Timing interpretation |
| --- | --- |
| `gate` | First forward crossing of the polygon in `dir`, with valid lateral and height bounds. |
| `landing` | First real ground contact on the horizontal patch, including a one-tick bhop. Ignore flyovers and contacts on other floors. |
| `teleport entry` | Match the selected Hammer trigger and destination, then timestamp the last source tick before transfer. |
| `teleport arrival` | Same confirmed entry time. The polygon and `landingFrame` depict the arrival surface for review. |

A Hammer ID alone does not imply a teleporter. For example, the four practice landings on `kz_module` reference the corresponding corner entities.

## Updating a course

1. Confirm the BSP, main course and movement mode. Compare several successful recordings, including fast lines and SKZ where available. Inspect major bypasses and alternative orders before choosing a reference.
2. Keep the intended route and protect objective visits. A key pickup followed by a return, as on `kz_d_decompile`, can be required. Cut a retry only when a recorded checkpoint reset matches a prior grounded or ladder state. Combine same-mode spans where position, velocity, direction and route coverage agree. Keep a single source when no safe join exists.
3. Prefer shared stage transfers, room exits, substantial landings and breaks between movement sequences. Use a forward gate if players can legitimately jump past a landing. Prefer roughly ten seconds or longer where practical. The map determines the split count. Beginnerblock uses the climb teleporter and upper deck for three sections. Goldbhop uses four gates for five sections.
4. Keep freely ordered rooms under a shared clock until a common exit. `kz_module`, `kz_xiaobitu` and `kz_zxp_final4` use one full-course interval. The shown path illustrates one possible order.
5. Check every timed marker at its exact reference tick and against the other recordings in sequence. Inspect misses, stacked floors, spawn and reset discontinuities, fail returns and large skips. Demote weak markers to practice when appropriate. Update geometry, evidence, replay recipes and bounds together. Recheck the relevant media before review.

## Run on a development server

Build `gokz-top-splits.sp` with the project includes, including the bundled sm-json library. Install the resulting plugin and `translations/gokz-top-splits.phrases.txt` under SourceMod. It needs GOKZ core and LocalDB, MovementAPI, SDKHooks, SDKTools and DHooks. No changes to GOKZ or AXEKZ plugins are required.

Run the exporter from this directory. Use the first command for an offline seed, the second for a server that only needs BSP identification, or the third for the website's layout importer. Omit `--map` for the whole catalog when all matching BSPs are available. Hash-only mode scans the supplied directory independently of the catalog.

```sh
python export.py /path/to/csgo/maps --map kz_ominous2
python export.py /path/to/csgo/maps --map kz_ominous2 --hash-only
python export.py /path/to/csgo/maps --map kz_ominous2 --site-json .local/website/layouts.json
python ../tests/test_split_export.py
python ../tests/test_split_storage.py
```

Copy the server files from `.local/exports/` to `addons/sourcemod/configs/gokz-top-splits/`. A `.json` seed contains one metadata line and a compact definition. A `.sha256` file contains the BSP hash and byte count and takes precedence over a stale seed. Re-export after replacing a BSP even if its byte count stays the same. The website file is a separate JSON document with a `data` array. Use the same BSPs and revision flags on both sides to produce identical layout IDs. The exporter never uploads files.

### Synchronization and storage

With `gokz-top-core` loaded, each map start requests `GET /v1/splits/layouts?map_name=…` using the configured API endpoint. A local hash adds the `bsp_sha256` filter. Without a local hash the plugin accepts only one distinct published BSP hash matching the current file size. Install a seed or hash file for reliable offline startup and for maps where different versions have the same size.

The plugin imports main-course revisions into LocalDB, then selects the newest stored revision per mode. A mode-specific layout overrides shared mode `-1`. A disabled revision suppresses older layouts and a disabled override also masks the shared layout. An empty response leaves local definitions available. After three seconds the server can use its local fallback. A late layout change waits for active split runs to finish. With no GOKZ.TOP core, only local data is used.

LocalDB provides the connection. The first load needs permission to add the layout table, two nullable record columns and indexes.

| Backend | Layouts | Existing run table | Definition and split payload |
| --- | --- | --- | --- |
| Official GOKZ SQLite | `course_split` | `Times` | SQLite JSONB if available, otherwise JSON text |
| Official GOKZ MySQL | `course_split` | `Times` | JSON |
| AXEKZ PostgreSQL | `gokz.course_split` | `gokz.record` | JSONB |

Each completed run links to its layout via `course_split_id`. The `split_times` payload contains `schema_version` and `arrival_ms`, keyed by marker. The original run time supplies the finish. AXEKZ uses the run UUID. Official GOKZ supplies no row ID in the insert notification, so the plugin requires exactly one matching new time after the start watermark. A missing notification or ambiguous match leaves the row untouched.

### Direct record uploads

Install the matching `gokz-top-records` plugin to send split data with eligible direct finishes. It obtains `course_split_id` and `split_times` synchronously from `GOKZTop_GetRunSplits` and queues them with the original `POST /v1/records` body. Retries reuse that body even after a restart or layout change. A missed intermediate arrival is JSON `null`. The existing record time supplies the finish. Uploads still work without the splits plugin, when a layout is unavailable, or when optional metadata cannot fit the existing queue entry. Existing queued records and relay uploads are unchanged.

### Reading the clocks

The runner sees the section time followed by cumulative time and a signed PB delta for each. Negative means faster. Both clocks use one finish regardless of teleport count. For normal style, `GET /v1/splits/pb` supplies the main-course site PB for the current player and mode. KZT and NKZ share a site leaderboard. The plugin refreshes the comparison when a matching direct record is accepted. If the site has no PB or is unavailable, or for another style, the fastest matching local run is used.

If the site PB lacks compatible split data, its finish time still counts. Missing section comparisons display a dash. The comparison stays fixed from the first timed marker through the finish. Chat rounds to hundredths of a second. Storage and delta calculations retain milliseconds.

Only the first valid hit of each marker counts. After a missed marker, a later arrival can still be timed. An interval needs both endpoints. Missing a split never changes run validity. Resumed relays and bonuses are excluded. Test normal and fast routes, a skipped boundary and a checkpoint reset before accepting a new layout.

### Player preferences

Type `!splits` or `/splits` in chat, use `sm_splits` in the console, or open **!o → Splits**.
Each press cycles the selected setting. GOKZ saves the choices per player.

| Setting | Choices in order, starting with the default |
| --- | --- |
| Show split | **Off** → Outlines only → Outlines + numbers |
| Split print | **Chat** → HUD → Off → Chat + HUD |
| Split sound | **Off** → Timing Pip → Wood Tap → Glass Tick |
| Split values | **Times + PB deltas** → Times only → PB deltas only |
| Times shown | **Split + total** → Split only → Total only |

Outlines show nearby timed areas and the crossing direction for gates. Players who previously enabled numbers get numbered outlines. Selecting a sound plays it privately. During a run, the selected cue plays once for each valid intermediate marker. The finish keeps its usual GOKZ sound.

**Split values** controls the numbers shown for each clock. **Times shown** chooses which clocks appear. With **Chat + HUD**, both displays use the same settings. For example, choose **PB deltas only** and **Total only** to show just the cumulative difference from your PB. A missing comparison displays a dash.

Chat combines the selected clocks in one message. The HUD shows each selected clock on a separate line for 2.5 seconds. Green means faster than your PB, red means slower, and a neutral colour means a tie at the displayed precision or no comparison. The colours also apply in **Times only** mode. Turning off split messages leaves timing, saved records, the selected sound and normal GOKZ finish messages unchanged.

Install all three WAV files from `sound/gokz-top/splits/` under the game directory and include them on your download server if applicable. New connections receive the cues through the map download list. Players connected during installation may need to reconnect to download them.

### Reviewing timed markers

Root admins can review the main course privately. `!splitview` toggles nearby numbered outlines. Cyan marks a landing, amber shows a gate and its crossing direction, and pink marks a course teleporter. Use `!splitview off` to hide the outlines.

With the timer stopped, use `!splittp 2` to visit marker 2. It keeps the chosen display or temporarily shows both outlines and numbers if both are off. `!splittp` or `!splittp next` advances, and `!splittp prev` goes back. Both wrap around. Review commands leave saved preferences unchanged. On Ominous2 the three markers are the notched terrace, the deck before the bhops and the final room entrance. Practice checkpoints and the finish are excluded.

The command looks for a clear, supported position facing the marker. It leaves you in place if none is available or if you are in a run, paused, racing or in segment practice.

### Publishing a layout revision

Increment `--revision` for every published change. Reusing an existing revision keeps the stored definition. Keep the same keys and versions for label or cosmetic changes. Default keys use the original checkpoint numbers, such as `cp1`. When renumbering, retain each surviving checkpoint's original `split_key` in the catalog and give new boundaries unused keys.

If a boundary moves, increment its `split_version` in the catalog. For a one-map trial, `--revision 2 --marker-version cp1=2` overrides that version on export. Its old arrival and the adjacent section comparisons become unavailable. Other compatible arrivals remain usable. Inserting a boundary also invalidates the interval that previously spanned it. Increment `--timing-version` for a new timing scheme to invalidate all old comparisons. Publish a higher revision with `--disabled` to suspend a layout without deleting history.
