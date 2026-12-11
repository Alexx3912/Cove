#!/bin/bash
# Builds dist/Cove.app and dist/Cove.dmg, then fails if the privacy scan finds personal info.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO"
DIST="$REPO/dist"
APP="$DIST/Cove.app"
ICON="$REPO/.build/AppIcon.icns"

# Only this script's own outputs: dist/full (the USB build) is left alone.
rm -rf "$APP" "$DIST/Cove.dmg" "$DIST/stage"
mkdir -p "$DIST"

echo "==> Compiling (release, arm64)"
SWIFT_FLAGS=(-c release --arch arm64 -Xswiftc -file-prefix-map -Xswiftc "$REPO=/Cove")
swift build "${SWIFT_FLAGS[@]}"
BIN="$(swift build "${SWIFT_FLAGS[@]}" --show-bin-path)/PocketVM"

echo "==> Assembling app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Cove"
strip -Sx "$APP/Contents/MacOS/Cove"
cp Resources/Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
swift scripts/make-icon.swift "$ICON"
cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"

echo "==> Signing (ad-hoc, no identity)"
xattr -cr "$APP"
codesign --force --sign - --options runtime --timestamp=none \
    --entitlements Resources/PocketVM.entitlements "$APP"
codesign --verify --strict --verbose=1 "$APP"

echo "==> Making DMG"
STAGE="$DIST/stage"
mkdir -p "$STAGE"
ditto --norsrc --noextattr "$APP" "$STAGE/Cove.app"
ln -s /Applications "$STAGE/Applications"
cp Resources/HOW-TO-OPEN.txt "$STAGE/HOW-TO-OPEN.txt"
hdiutil create -quiet -volname Cove -srcfolder "$STAGE" -ov -format UDZO "$DIST/Cove.dmg"
rm -rf "$STAGE"
xattr -c "$DIST/Cove.dmg"

echo "==> Privacy scan"
"$REPO/scripts/privacy-scan.sh" "$DIST/Cove.dmg"
xattr -c "$DIST/Cove.dmg"   # mounting can leave a checksum attribute with this Mac's disk ID
[ -z "$(xattr "$DIST/Cove.dmg" | grep -v '^com.apple.provenance$')" ] || { echo "DMG still has extended attributes"; exit 1; }
echo "==> Done: $(du -h "$DIST/Cove.dmg" | cut -f1) dist/Cove.dmg"
