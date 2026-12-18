#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if (( $# > 1 )); then exit 2; fi
if (( $# )); then exec python3 -B security/audit.py --package-only --dmg "$1"; fi
exec python3 -B security/audit.py
