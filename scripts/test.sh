#!/bin/bash
# Always test the current source, not a stale local bundle.
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build.sh
APP=build/HopBar.app
plutil -lint "$APP/Contents/Info.plist"
for suite in settings repair failover stability; do
    "$APP/Contents/MacOS/HopBar" "--$suite-test"
done
python3 -B -m unittest discover -s Tests -v
./scripts/check_privacy.sh
