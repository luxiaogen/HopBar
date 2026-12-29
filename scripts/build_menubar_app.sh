#!/bin/bash
# 编译并打包一个 macOS 原生菜单栏（NSStatusItem）小程序。
# 仅依赖 Xcode Command Line Tools，无需完整 Xcode。
#
# 用法:
#   build_menubar_app.sh --name MyApp --bundle-id com.example.myapp \
#                        [--display-name "我的工具"] [--sources ./Sources] \
#                        [--out ./build] [--min-macos 13.0]
set -euo pipefail

NAME=""
BUNDLE_ID=""
DISPLAY_NAME=""
SOURCES="Sources"
OUT="build"
MIN_MACOS="13.0"

usage() {
    sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --name)         NAME="$2"; shift 2 ;;
        --bundle-id)    BUNDLE_ID="$2"; shift 2 ;;
        --display-name) DISPLAY_NAME="$2"; shift 2 ;;
        --sources)      SOURCES="$2"; shift 2 ;;
        --out)          OUT="$2"; shift 2 ;;
        --min-macos)    MIN_MACOS="$2"; shift 2 ;;
        -h|--help)      usage; exit 0 ;;
        *) echo "未知参数: $1" >&2; usage >&2; exit 2 ;;
    esac
done

[[ -n "$NAME" ]]      || { echo "缺少 --name" >&2; exit 2; }
[[ -n "$BUNDLE_ID" ]] || { echo "缺少 --bundle-id" >&2; exit 2; }
[[ -n "$DISPLAY_NAME" ]] || DISPLAY_NAME="$NAME"
[[ -d "$SOURCES" ]]   || { echo "源码目录不存在: $SOURCES" >&2; exit 2; }

command -v swiftc >/dev/null || { echo "找不到 swiftc，请先安装 Xcode Command Line Tools: xcode-select --install" >&2; exit 1; }

ARCH="$(uname -m)"
[[ "$NAME" =~ ^[A-Za-z0-9_-]+$ && -n "$OUT" && ! -L "$OUT" ]] || { echo "无效的名称或输出目录" >&2; exit 2; }
mkdir -p "$OUT"
TARGET="$OUT/$NAME.app"
if [[ -L "$TARGET" ]] || { [[ -e "$TARGET" ]] && [[ ! -d "$TARGET" ||
    "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$TARGET/Contents/Info.plist" 2>/dev/null)" != "$BUNDLE_ID" ]]; }; then
    echo "拒绝覆盖非目标应用" >&2
    exit 2
fi
STAGE="$(mktemp -d "$OUT/.build.XXXXXXXX")"
APP_DIR="$STAGE/$NAME.app"
BIN="$APP_DIR/Contents/MacOS/$NAME"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

echo "==> 编译 $NAME ($ARCH, 最低 macOS $MIN_MACOS)"
swiftc \
    -swift-version 5 \
    -O \
    -target "${ARCH}-apple-macos${MIN_MACOS}" \
    -framework Cocoa \
    -o "$BIN" \
    "$SOURCES"/*.swift

echo "==> 写入 Info.plist"
cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>$NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$DISPLAY_NAME</string>
    <key>CFBundleExecutable</key>
    <string>$NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.2.0</string>
    <key>CFBundleVersion</key>
    <string>3</string>
    <key>LSMinimumSystemVersion</key>
    <string>$MIN_MACOS</string>
    <!-- 关键：无 Dock 图标的纯后台/菜单栏应用 -->
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

echo "==> 临时签名"
codesign --force --sign - "$APP_DIR"
codesign --verify --strict "$APP_DIR"
if [[ -d "$TARGET" ]]; then mv "$TARGET" "$STAGE/previous.app"; fi
if ! mv "$APP_DIR" "$TARGET"; then
    if [[ -d "$STAGE/previous.app" ]]; then mv "$STAGE/previous.app" "$TARGET"; fi
    exit 1
fi
rm -r "$STAGE"
echo "==> 完成: $TARGET"
