#!/bin/bash
# Usage: privacy-scan.sh <PocketVM.dmg | PocketVM.app | binary>
# Exits 1 if anything identifying the person who built it is found (or if the scan itself can't run properly).
set -o pipefail
TARGET="$1"
MNT=""
cleanup() { if [ -n "$MNT" ]; then hdiutil detach -quiet "$MNT" >/dev/null 2>&1; rmdir "$MNT" 2>/dev/null; fi; true; }
trap cleanup EXIT

FAIL=0
fail() { echo "$1"; FAIL=1; }

if [[ "$TARGET" == *.dmg ]]; then
    # com.apple.provenance is a tiny kernel-managed tag that can't be removed and holds nothing personal.
    XA="$(xattr "$TARGET" 2>/dev/null | grep -v '^com.apple.provenance$')"
    [ -n "$XA" ] && fail "LEAK: DMG carries extended attributes: $(echo $XA)"
    MNT="$(mktemp -d)"
    hdiutil attach -quiet -nobrowse -readonly -noverify -mountpoint "$MNT" "$TARGET" || { echo "could not mount $TARGET"; exit 2; }
    ROOT="$MNT"
else
    ROOT="$TARGET"
fi

ME="${USER:-$(id -un)}"
MYHOME="${HOME:-$(eval echo "~$ME")}"
FULLNAME="$(id -F 2>/dev/null)"
NEEDLES="$(mktemp)"
{
    echo "$ME"
    echo "$MYHOME"
    echo "$FULLNAME"
    for word in $FULLNAME; do echo "$word"; done
    scutil --get ComputerName 2>/dev/null
    scutil --get LocalHostName 2>/dev/null
    git config --global --includes user.email 2>/dev/null
    git config --system --includes user.email 2>/dev/null
    echo "/Users/"
} | awk 'length($0) >= 4' | sort -u > "$NEEDLES"
COUNT=$(wc -l < "$NEEDLES" | tr -d ' ')
[ "$COUNT" -lt 3 ] && fail "SCAN ERROR: only $COUNT search terms; refusing to pass"

while IFS= read -r -d '' f; do
    hits="$(grep -aoiF -f "$NEEDLES" "$f")"; status=$?
    if [ "$status" -eq 2 ]; then
        fail "SCAN ERROR: could not read ${f#$ROOT/}"
    elif [ -n "$hits" ]; then
        fail "LEAK in ${f#$ROOT/}:"
        echo "$hits" | sort -u | sed 's/^/    /'
    fi
done < <(find "$ROOT" -type f -print0)

APP="$(find "$ROOT" -maxdepth 1 -name '*.app' -print -quit 2>/dev/null)"
if [ -n "$APP" ]; then
    SIG="$(codesign -dv "$APP" 2>&1)"
    echo "$SIG" | grep -q "Signature=adhoc" || fail "LEAK: app is not ad-hoc signed"
    echo "$SIG" | grep -q "TeamIdentifier=not set" || fail "LEAK: app has a TeamIdentifier"
elif [ -n "$MNT" ]; then
    fail "SCAN ERROR: no .app found in the DMG"
fi
rm -f "$NEEDLES"

if [ "$FAIL" -ne 0 ]; then
    echo "PRIVACY SCAN FAILED"
    exit 1
fi
echo "PRIVACY SCAN PASSED ($COUNT search terms)"
