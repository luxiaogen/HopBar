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
test_dir="$(mktemp -d)"
trap 'rm -f "$test_dir/window-test"; rmdir "$test_dir"' EXIT
sources=()
for file in Sources/*.swift; do
    if [[ "$file" != Sources/main.swift ]]; then sources+=("$file"); fi
done
for suite in SettingsWindow AIExit; do
    swiftc -swift-version 5 -framework Cocoa -o "$test_dir/window-test" "Tests/$suite/main.swift" "${sources[@]}"
    "$test_dir/window-test"
done
./scripts/check_privacy.sh
