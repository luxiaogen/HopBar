#!/bin/bash
# Rebuild and test the exact bundle that will be shipped.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -m)" == arm64 ]] || { echo "请在 Apple Silicon 原生终端中打包" >&2; exit 1; }
./scripts/test.sh

APP=build/HopBar.app
BIN=Contents/MacOS/HopBar
ARCH="$(lipo -archs "$APP/$BIN")"
[[ "$ARCH" == arm64 ]] || { echo "应用架构不符合发布要求" >&2; exit 1; }
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "无效版本号" >&2; exit 1; }
ZIP="HopBar-v$VERSION-$ARCH.zip"
STAGE="$(mktemp -d build/.release.XXXXXXXX)"
trap 'rm -r "$STAGE"' EXIT

ditto -c -k --norsrc --noextattr --noacl --keepParent "$APP" "$STAGE/$ZIP"
ditto -x -k "$STAGE/$ZIP" "$STAGE/unpacked"
codesign --verify --strict --verbose=2 "$STAGE/unpacked/HopBar.app"
cmp "$APP/$BIN" "$STAGE/unpacked/HopBar.app/$BIN"
(
    cd "$STAGE"
    shasum -a 256 "$ZIP" > "$ZIP.sha256"
    shasum -a 256 -c "$ZIP.sha256"
)
mv "$STAGE/$ZIP" "$STAGE/$ZIP.sha256" build/
echo "已生成 build/$ZIP 和 build/$ZIP.sha256"
