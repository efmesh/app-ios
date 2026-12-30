#!/bin/sh
# Copy the shared venue map package (efmesh-app map/package) into the app, at build time, like the
# Android app's syncMapPackage Gradle task. Copies exactly the files manifest.json lists (styles,
# GeoJSON, search index, sprite, glyphs), checks each one's sha256, and leaves out what the apps do
# not use: the old landmarks files and the local official-art overlay (years/*/official-overlay.*,
# never listed in the manifest).
#
# Usage: scripts/sync-map.sh <dest-dir>
#   Source: $EFMESH_MAP_DIR, else ../efmesh-app/map/package next to this repo. $EFMESH_MAP_COMMIT names its
#   efmesh-app commit when the copy is not a git checkout (written to MapPackage/SOURCE).
# Xcode runs it as the "Sync map package" build phase (project.yml) with dest = the app's MapPackage folder.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
SRC=${EFMESH_MAP_DIR:-$here/../efmesh-app/map/package}
DEST=${1:?usage: sync-map.sh <dest-dir>}
EXCLUDE="landmarks.geojson landmarks-placeholder.json"

if [ ! -f "$SRC/manifest.json" ]; then
  echo "error: no map package at $SRC: check out efmesh-app next to this repo or set EFMESH_MAP_DIR" >&2
  exit 1
fi
for st in style-day.json style-night.json; do
  if grep -q official-overlay "$SRC/$st"; then
    echo "error: $st was built with EFMAP_OVERLAY=1 (official map artwork): rebuild the styles without it" >&2
    exit 1
  fi
done

tmp="$DEST.tmp.$$"
rm -rf "$tmp"; mkdir -p "$tmp"
trap 'rm -rf "$tmp"' EXIT
M=$SRC/manifest.json
n=$(/usr/bin/plutil -extract files raw -o - "$M")
i=0
while [ "$i" -lt "$n" ]; do
  path=$(/usr/bin/plutil -extract "files.$i.path" raw -o - "$M")
  sha=$(/usr/bin/plutil -extract "files.$i.sha256" raw -o - "$M")
  i=$((i + 1))
  case " $EXCLUDE " in *" $path "*) continue ;; esac
  case "$path" in *official-overlay*|/*|*..*) echo "error: unexpected path in manifest: $path" >&2; exit 1 ;; esac
  got=$(/usr/bin/shasum -a 256 "$SRC/$path" | cut -d' ' -f1)
  if [ "$got" != "$sha" ]; then echo "error: $path does not match manifest.json (rebuild the map package)" >&2; exit 1; fi
  mkdir -p "$tmp/$(dirname "$path")"
  cp "$SRC/$path" "$tmp/$path"
done
cp "$M" "$tmp/manifest.json"
# Where it came from, for anyone looking inside the app bundle.
echo "${EFMESH_MAP_COMMIT:-$(git -C "$SRC" rev-parse --short HEAD 2>/dev/null || echo unknown)}" > "$tmp/SOURCE"
rm -rf "$DEST"; mv "$tmp" "$DEST"; trap - EXIT
echo "map package: $(find "$DEST" -type f | wc -l | tr -d ' ') files from $SRC"
