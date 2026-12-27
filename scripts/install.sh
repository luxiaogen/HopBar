#!/bin/bash
# 构建并安装到 /Applications，然后启动。
# 若已开启开机自启，把 LaunchAgent 指向安装后的路径（否则它仍指向 build/ 里的副本）。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NAME="HopBar"
LABEL="com.luxiaogen.hopbar"
SRC="$ROOT/build/$NAME.app"
DEST="${DEST-/Applications/$NAME.app}"
EXE="$DEST/Contents/MacOS/$NAME"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"

reject() { echo "拒绝安装：$1" >&2; exit 2; }
[[ "$DEST" == "/Applications/$NAME.app" || "$DEST" == "$HOME/Applications/$NAME.app" ]] ||
    reject "仅支持 /Applications 或 ~/Applications 下的 $NAME.app"
PARENT="${DEST%/*}"
[[ "$PARENT" == /* && -d "$PARENT" && "$(cd -P "$PARENT" && pwd)" == "$PARENT" ]] ||
    reject "应用目录必须存在且不能经过符号链接"

validate_destination() {
    [[ ! -L "$DEST" ]] || reject "目标不能是符号链接"
    if [[ -e "$DEST" ]]; then
        [[ -d "$DEST" && ! -L "$DEST/Contents" && ! -L "$DEST/Contents/MacOS" &&
            -f "$EXE" && -x "$EXE" && ! -L "$EXE" &&
            -f "$DEST/Contents/Info.plist" && ! -L "$DEST/Contents/Info.plist" &&
            "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DEST/Contents/Info.plist" 2>/dev/null)" == "$LABEL" ]] ||
            reject "目标不是已识别的 $NAME 应用"
    fi
}
validate_destination
"$ROOT/scripts/build.sh"
STAGE="$(mktemp -d "$PARENT/.hopbar.XXXXXXXX")"
ditto "$SRC" "$STAGE/$NAME.app"
codesign --verify --strict "$STAGE/$NAME.app"
validate_destination

# 新包校验完成后才停掉旧实例，替换失败时保留原包。
launchctl bootout "$DOMAIN/$LABEL" >/dev/null 2>&1 || true
pkill -x "$NAME" >/dev/null 2>&1 || true
for _ in 1 2 3 4 5; do pgrep -x "$NAME" >/dev/null || break; sleep 1; done
if [[ -d "$DEST" ]]; then mv "$DEST" "$STAGE/previous.app"; fi
if ! mv "$STAGE/$NAME.app" "$DEST"; then
    if [[ -d "$STAGE/previous.app" ]]; then mv "$STAGE/previous.app" "$DEST"; fi
    echo "安装失败，请检查 $STAGE" >&2
    exit 1
fi
rm -r "$STAGE"

# 3. 已开启自启时，重写 plist 中的可执行路径并重新加载
if [[ -f "$PLIST" ]]; then
    /usr/libexec/PlistBuddy -c "Set :ProgramArguments:0 $EXE" "$PLIST"
    echo "==> 开机自启已指向 $EXE"
    if launchctl bootstrap "$DOMAIN" "$PLIST" >/dev/null 2>&1; then
        echo "==> 已通过 launchd 启动"
        exit 0
    fi
fi

# 4. 无自启（或 bootstrap 失败）时直接打开
open "$DEST"
echo "==> 已启动 $DEST"
