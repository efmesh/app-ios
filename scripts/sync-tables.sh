#!/bin/sh
# Copy the shared tables from efmesh-app spec/ into the app at build time, like sync-map.sh does for the map
# package and the Android app's GenerateSharedTables task (Lead decision after PARITY-REVIEW: one source for both
# apps). Today: spec/name-suggestions.json. The place-kind words (map/package/place-kinds.json) come with the map
# package (sync-map.sh), checked against its manifest.
#
# Usage: scripts/sync-tables.sh <dest-dir>
#   Source: $EFMESH_SPEC_DIR, else ../efmesh-app/spec next to this repo.
# Xcode runs it as the "Sync shared tables" build phase (project.yml) with dest = the app's SharedTables folder.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
SRC=${EFMESH_SPEC_DIR:-$here/../efmesh-app/spec}
DEST=${1:?usage: sync-tables.sh <dest-dir>}
FILES="name-suggestions.json"

for f in $FILES; do
  if [ ! -f "$SRC/$f" ]; then
    echo "error: no $f in $SRC: check out efmesh-app next to this repo or set EFMESH_SPEC_DIR" >&2
    exit 1
  fi
  # The app reads format 1 with non-empty first/second lists: refuse anything else at build time.
  if [ "$(/usr/bin/plutil -extract format raw -o - "$SRC/$f" 2>/dev/null)" != "1" ]; then
    echo "error: $SRC/$f is not format 1" >&2; exit 1
  fi
  for k in first second; do
    n=$(/usr/bin/plutil -extract "$k" raw -o - "$SRC/$f" 2>/dev/null || echo 0)
    if [ "$n" -lt 1 ]; then echo "error: $SRC/$f has no '$k' list" >&2; exit 1; fi
  done
done

mkdir -p "$DEST"
for f in $FILES; do cp "$SRC/$f" "$DEST/$f"; done
echo "shared tables: $FILES from $SRC"
