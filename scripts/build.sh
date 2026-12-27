#!/bin/bash
# 编译 → 打包 → 嵌入图标 → 签名，产出 build/HopBar.app
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

NAME="HopBar"
BUNDLE_ID="com.luxiaogen.hopbar"
ICNS="$ROOT/Resources/AppIcon.icns"

PYTHON="${PYTHON:-python3}"

# 1. 图标（缺失时生成）
if [[ ! -f "$ICNS" ]]; then
    echo "==> 生成应用图标"
    "$PYTHON" "$ROOT/scripts/make_icon.py" --root "$ROOT"
fi

# 2. 编译与打包
"$ROOT/scripts/build_menubar_app.sh" \
    --name "$NAME" \
    --bundle-id "$BUNDLE_ID" \
    --sources "$ROOT/Sources" \
    --out "$ROOT/build"

# 3. 嵌入图标并声明 CFBundleIconFile（不带扩展名）
APP="$ROOT/build/$NAME.app"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/LICENSE"
if [[ -f "$ICNS" ]]; then
    cp "$ICNS" "$APP/Contents/Resources/AppIcon.icns"
    /usr/libexec/PlistBuddy -c "Delete :CFBundleIconFile" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
    echo "==> 已嵌入图标"
fi

codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "==> 完成: $APP"
echo "    启动: open \"$APP\""
echo "    自检: \"$APP/Contents/MacOS/$NAME\" --selftest"
