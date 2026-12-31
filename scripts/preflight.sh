#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if (( $# > 1 )); then exit 2; fi
# Release gate. CI cannot enforce this: its SDK skips the macOS 27.3 permission code.
# Same query as swift build: the default SDK, honouring SDKROOT and DEVELOPER_DIR.
sdk=$(xcrun --show-sdk-version)
if ! awk -F. '{ exit !($1 > 27 || ($1 == 27 && $2 >= 3)) }' <<< "$sdk"; then
  echo "Release gate failed: macOS SDK 27.3 or newer is required (found ${sdk:-none}). An older SDK leaves out the 27.3 permission code." >&2
  exit 1
fi
if (( $# )); then exec python3 -B security/audit.py --package-only --dmg "$1"; fi
exec python3 -B security/audit.py
