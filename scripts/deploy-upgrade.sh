#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 ]]; then
  echo "Usage: bash scripts/deploy-upgrade.sh EXTRACTED_PACKAGE GAME_DIRECTORY" >&2
  exit 1
fi
package="$1"
game="$2"
if [[ ! -d "$game" || ! -d "$package/addons" || ! -d "$package/materials" ||
      ! -s "$package/addons/sourcemod/plugins/gokz-top-replays.smx" ]]; then
  echo "Expected an existing game directory and a package containing addons, materials, and the replay uploader." >&2
  exit 1
fi

if [[ -f "$game/addons/sourcemod/data/sqlite/gokz-top-replays.sq3" &&
      ! -f "$game/addons/sourcemod/data/gokz-top-replays/sqlite-export-complete" ]]; then
  echo "Before starting the new uploader, migrate any unfinished jump uploads with scripts/migrate-jump-queue.py. See README.md." >&2
fi
rsync -ac -- "$package/addons/" "$game/addons/"
rsync -ac -- "$package/materials/" "$game/materials/"
echo "Runtime files installed; existing configuration and unrelated files preserved."
echo "The replay uploader no longer needs gokz_top_replay_fs. Retire the old extension during a planned shutdown."
