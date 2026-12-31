#!/bin/bash
# Builds build/Tunluk.app (release, Apple Silicon) and signs it.
# Uses $SIGN_ID if set, else "Tunluk Dev", else ad-hoc. With ad-hoc signing macOS forgets the Accessibility
# permission after every rebuild.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ -z "${SIGN_ID:-}" ]; then
  IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"   # no pipe: grep -q + pipefail can misreport
  if grep -q "Tunluk Dev" <<<"$IDENTITIES"; then
    SIGN_ID="Tunluk Dev"
  else
    SIGN_ID="-"
    echo "Note: ad-hoc signing. To avoid re-granting the permission after every build, run once: bash scripts/setup_signing.sh"
  fi
fi
swift build -c release --arch arm64 --product Tunluk --disable-sandbox -debug-info-format none 2>&1 | grep -v "ld: warning: search path" | tail -20
BIN="$(swift build -c release --arch arm64 --show-bin-path)/Tunluk"
APP="build/Tunluk.app"
# Quit only a running copy of this build, never the installed app.
for pid in $(pgrep -x Tunluk || true); do
  if [ "$(LC_ALL=en_US.UTF-8 ps -o comm= -p "$pid")" -ef "$PWD/$APP/Contents/MacOS/Tunluk" ]; then kill "$pid" || true; fi
done
rm -rf "$APP"                                  # start clean, no leftovers from earlier builds
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"   # same path every build
cp "$BIN" "$APP/Contents/MacOS/Tunluk"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/icon/tunluk-icon.png "$APP/Contents/Resources/Logo.png"
cp Resources/intro/intro.html "$APP/Contents/Resources/intro.html"
# GPLv3: every copy of the binary carries the licence. Added before signing so the seal covers it.
[ -f LICENSE ] || { echo "ERROR: LICENSE is missing; not building an app without it." >&2; exit 1; }
cp LICENSE "$APP/Contents/Resources/LICENSE"
xattr -cr "$APP" 2>/dev/null || true   # no file-ids or quarantine flags left in the package
# Pin the designated requirement to the signing certificate (not the per-build cdhash), so
# macOS privacy permissions survive rebuilds. Ad-hoc signing ("-") has no certificate.
if [ "$SIGN_ID" != "-" ]; then
  if [[ "$SIGN_ID" =~ ^[0-9A-Fa-f]{40}$ ]]; then LEAF="$SIGN_ID"
  else LEAF="$(security find-certificate -c "$SIGN_ID" -Z 2>/dev/null | awk '/SHA-1/{print $3; exit}')"; fi
fi
if [ -n "${LEAF:-}" ]; then
  codesign --force --options runtime --sign "$SIGN_ID" --identifier com.jk.tunluk \
    -r="designated => identifier \"com.jk.tunluk\" and certificate leaf = H\"$LEAF\"" "$APP"
else
  codesign --force --options runtime --sign "$SIGN_ID" --identifier com.jk.tunluk "$APP"
fi
codesign --verify --strict "$APP" || { echo "ERROR: signature verification failed: $APP" >&2; exit 1; }
echo "OK: $APP (signed with: $SIGN_ID)"

