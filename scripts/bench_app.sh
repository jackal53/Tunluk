#!/bin/bash
# Keep developer products and the helper isolated from the release package.
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/bench/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
if [ -z "${SIGN_ID:-}" ]; then
  IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"   # no pipe: grep -q + pipefail can misreport
  if grep -q "Tunluk Dev" <<<"$IDENTITIES"; then
    SIGN_ID="Tunluk Dev"
  else
    SIGN_ID="-"
    echo "Note: ad-hoc signing. To avoid re-granting the permission after every build, run once: bash scripts/setup_signing.sh"
  fi
fi

flags=(-c release --arch arm64 --scratch-path .build/bench -Xswiftc -Dtunluk_dev)
swift build "${flags[@]}" --disable-sandbox -debug-info-format none
BIN="$(swift build "${flags[@]}" --show-bin-path)"
APP="build/Tunluk-bench.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/"{MacOS,Resources,Helpers}
cp "$BIN/Tunluk" "$APP/Contents/MacOS/Tunluk"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/icon/tunluk-icon.png "$APP/Contents/Resources/Logo.png"
cp Resources/intro/intro.html "$APP/Contents/Resources/intro.html"

HELPER="$APP/Contents/Helpers/TunlukBenchTarget"
cp "$BIN/TunlukBenchTarget" "$HELPER"
codesign --force --options runtime --sign "$SIGN_ID" --identifier com.jk.tunluk.benchtarget "$HELPER"
codesign --verify --strict "$HELPER"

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
codesign --verify --strict "$APP" && echo "OK: $APP (signed with: $SIGN_ID)"
