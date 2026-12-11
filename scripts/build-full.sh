#!/bin/bash
# Builds dist/full/Cove.app: the app with the ready-made macOS VM built in (one thing to hand out).
# Usage: scripts/build-full.sh <folder containing the .cove files>
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${1:?folder with .cove (or older .pocketvm) files}"
cd "$REPO"
scripts/build.sh
OUT="$REPO/dist/full"
APP="$OUT/Cove.app"
rm -rf "$OUT"; mkdir -p "$OUT"
ditto --norsrc --noextattr dist/Cove.app "$APP"
mkdir -p "$APP/Contents/Resources/ReadyMade"
shopt -s nullglob
for f in "$SRC"/*.cove "$SRC"/*.pocketvm; do
    n="$(basename "$f")"; cp -c "$f" "$APP/Contents/Resources/ReadyMade/${n%.*}.cove"
done
cp Resources/HOW-TO-OPEN.txt "$APP/Contents/Resources/"
xattr -cr "$APP"
echo "==> Signing the full app (hashes about 22 GB, takes a minute)"
codesign --force --sign - --options runtime --timestamp=none --entitlements Resources/PocketVM.entitlements "$APP"
codesign --verify --strict "$APP"
scripts/privacy-scan-disk.py "$APP"/Contents/Resources/ReadyMade/*.cove | tail -2
echo "==> Done: $(du -sh "$APP" | cut -f1) $APP"
