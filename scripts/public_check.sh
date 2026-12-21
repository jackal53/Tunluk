#!/bin/bash
# Verify the final signed, notarized artifacts. Never publishes.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# != 1 || ! -f "$1" ]]; then echo "Usage: bash scripts/public_check.sh build/FILE.dmg" >&2; exit 2; fi
python3 -B security/test_audit.py
python3 -B security/test_network_audit.py
python3 -B security/network_audit.py
bash scripts/preflight.sh "$1"
codesign --verify --strict "$1"
xcrun stapler validate "$1" >/dev/null
echo "Automated distribution checks passed. Review the manual checklist before release."
