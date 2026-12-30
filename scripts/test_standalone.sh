#!/bin/sh
# Synthetic regressions. No real AX requests, screenshots or hotkey registrations.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/tunluk-tests.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

swiftc -O Sources/TunlukCore/PreviewGate.swift security/PreviewBudget.swift -o "$work/preview"
"$work/preview"
swiftc Sources/Tunluk/ShortcutRegistration.swift security/ShortcutRegistrationTests.swift -o "$work/shortcuts"
"$work/shortcuts"

# Link the same core geometry code used by the app, independently of XCTest.
swiftc -emit-library -static -emit-module -module-name TunlukCore \
    -emit-module-path "$work/TunlukCore.swiftmodule" Sources/TunlukCore/*.swift \
    -o "$work/libTunlukCore.a"
swiftc -I "$work" -L "$work" -lTunlukCore Sources/Tunluk/Windows.swift \
    Tests/AXScan/main.swift -o "$work/ax-scan"
"$work/ax-scan"
