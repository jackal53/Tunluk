#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Distribution builds need the public per-app control API introduced in SDK 27.3.
sdk=$(xcrun --show-sdk-version)
if ! awk -F. '{ exit !($1 > 27 || ($1 == 27 && $2 >= 3)) }' <<< "$sdk"; then
  echo "Tunluk distribution requires macOS SDK 27.3 or newer (found $sdk)." >&2
  exit 1
fi
# A DMG is what gets distributed, so never let build_app.sh pick a certificate on its own.
if [[ -z "${SIGN_ID:-}" ]]; then
  echo "Set SIGN_ID to choose how the DMG app is signed: SIGN_ID=- (ad hoc) or SIGN_ID=\"<certificate name>\"." >&2
  exit 1
fi
export SIGN_ID
[[ -f LICENSE ]] || { echo "LICENSE is missing; not building a DMG without it." >&2; exit 1; }
APP="build/Tunluk.app"
# Always rebuild so the DMG never ships a stale app.
bash scripts/build_app.sh

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
[[ "$VERSION" =~ ^[0-9A-Za-z._-]+$ ]] || { echo "Invalid version: $VERSION" >&2; exit 1; }
VOLUME="Tunluk"
OUTPUT="build/Tunluk-$VERSION.dmg"

detach() { hdiutil detach "$1" -quiet 2>/dev/null || { sleep 2; hdiutil detach "$1" -force -quiet; }; }
if [[ -d "/Volumes/$VOLUME" ]]; then
  echo "A volume with the same name is mounted. Aborted." >&2
  exit 2
fi

TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp/}tunluk-dmg.XXXXXX")
MOUNTED=0
cleanup() {
  if (( MOUNTED )); then
    detach "$MOUNT" || { echo "Warning: could not detach $MOUNT; temporary folder left in place." >&2; return; }
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

mkdir -p "$TMP_DIR/swift-cache"
CLANG_MODULE_CACHE_PATH="$TMP_DIR/swift-cache" SWIFT_MODULE_CACHE_PATH="$TMP_DIR/swift-cache" \
  swift scripts/make_dmg_background.swift

STAGING="$TMP_DIR/staging"
MOUNT="/Volumes/$VOLUME"
mkdir -p "$STAGING/.background" build
ditto "$APP" "$STAGING/Tunluk.app"
ln -s /Applications "$STAGING/Applications"
cp Resources/dmg/background.tiff "$STAGING/.background/background.tiff"

hdiutil create -srcfolder "$STAGING" -fs HFS+ -volname "$VOLUME" -format UDRW "$TMP_DIR/readwrite.dmg"
hdiutil attach -quiet -noautoopen "$TMP_DIR/readwrite.dmg"
MOUNTED=1

if ! osascript - "$VOLUME" "$MOUNT" <<'APPLESCRIPT'
on run argv
    set volumeName to item 1 of argv
    set mountPath to item 2 of argv
    tell application "Finder"
        try
            open disk volumeName
            set diskWindow to container window of disk volumeName
            set current view of diskWindow to icon view
            set toolbar visible of diskWindow to false
            set statusbar visible of diskWindow to false
            try
                set pathbar visible of diskWindow to false
            end try
            try
                set sidebar width of diskWindow to 0
            end try
            -- 660x436 content + 28 pt title bar (background is 436 tall)
            set bounds of diskWindow to {200, 120, 860, 584}
            set opts to icon view options of diskWindow
            set icon size of opts to 128
            set text size of opts to 13
            set label position of opts to bottom
            set arrangement of opts to not arranged
            set background picture of opts to (POSIX file (mountPath & "/.background/background.tiff") as alias)
            set position of item "Tunluk.app" of disk volumeName to {180, 190}
            set position of item "Applications" of disk volumeName to {480, 190}
            update disk volumeName without registering applications
            delay 1
            -- Re-open once so Finder persists the window size with the toolbar hidden.
            close diskWindow
            open disk volumeName
            set diskWindow to container window of disk volumeName
            set toolbar visible of diskWindow to false
            set statusbar visible of diskWindow to false
            set bounds of diskWindow to {200, 120, 860, 584}
            delay 1
            close diskWindow
        on error errorMessage number errorNumber
            try
                close container window of disk volumeName
            end try
            error errorMessage number errorNumber
        end try
    end tell
end run
APPLESCRIPT
then
  echo "Warning: could not set the Finder layout; the DMG will be created with the default view." >&2
fi

sync
detach "$MOUNT"
MOUNTED=0
hdiutil convert "$TMP_DIR/readwrite.dmg" -quiet -format UDZO -o "$TMP_DIR/final.dmg"
mv -f "$TMP_DIR/final.dmg" "$OUTPUT"
echo "Local build only. Before distribution run bash scripts/public_check.sh $OUTPUT"
