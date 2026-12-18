#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 ]]; then
  echo "Usage: bash scripts/deploy-upgrade.sh EXTRACTED_PACKAGE GAME_DIRECTORY" >&2
  exit 1
fi
package="$1"
game="$2"
if [[ ! -d "$game" || ! -d "$package/addons" || ! -d "$package/materials" ||
      ! -s "$package/addons/sourcemod/plugins/gokz-top-jumpstats.smx" ]]; then
  echo "Expected an existing game directory and a package containing addons, materials, and the jumpstats uploader." >&2
  exit 1
fi

plugins="$game/addons/sourcemod/plugins"
for module in core servers profile maps records jumpstats; do
  test -s "$package/addons/sourcemod/plugins/gokz-top-$module.smx" || exit 1
done
command -v rsync >/dev/null
mkdir -p "$plugins/disabled"
backup=""
for module in core servers profile maps records jumpstats; do
  file="gokz-top-$module.smx"
  if [[ -f "$plugins/$file" ]] && ! cmp -s "$plugins/$file" "$package/addons/sourcemod/plugins/$file"; then
    [[ -n "$backup" ]] || backup=$(mktemp -d "$plugins/disabled/upgrade-XXXXXXXX")
    cp -p -- "$plugins/$file" "$backup/$file"
  fi
done
for module in board ljroom reviews replays; do
  old="gokz-top-$module.smx"
  if [[ -f "$plugins/$old" ]]; then
    [[ -n "$backup" ]] || backup=$(mktemp -d "$plugins/disabled/upgrade-XXXXXXXX")
    mv -- "$plugins/$old" "$backup/$old"
  fi
done
if [[ -n "$backup" ]]; then echo "Archived previous plugins in $backup"; fi
rsync -ac --exclude='/sourcemod/plugins/gokz-top-board.smx' \
  --exclude='/sourcemod/plugins/gokz-top-ljroom.smx' \
  --exclude='/sourcemod/plugins/gokz-top-reviews.smx' \
  --exclude='/sourcemod/plugins/gokz-top-replays.smx' -- "$package/addons/" "$game/addons/"
rsync -ac -- "$package/materials/" "$game/materials/"
echo "Runtime files installed; existing configuration and unrelated files preserved."
echo "The replay uploader no longer needs gokz_top_replay_fs. Retire the old extension during a planned shutdown."
