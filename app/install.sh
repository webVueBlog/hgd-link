#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="HGD远程"
SRC="build/$APP_NAME.app"
TARGET_DIR="${1:-/Applications}"
TARGET="$TARGET_DIR/$APP_NAME.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

if [ ! -d "$SRC" ]; then
    echo "未找到 $SRC，请先运行 ./build.sh"
    exit 1
fi

if pgrep -f "HGDRemote" >/dev/null 2>&1; then
    echo "检测到 HGD远程 正在运行，请先退出后再安装。"
    exit 1
fi

if [ ! -w "$TARGET_DIR" ]; then
    echo "$TARGET_DIR 不可写，改为安装到 ~/Applications"
    TARGET_DIR="$HOME/Applications"
    mkdir -p "$TARGET_DIR"
    TARGET="$TARGET_DIR/$APP_NAME.app"
fi

rm -rf "$TARGET"
ditto "$SRC" "$TARGET"
xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true

# Prefer the installed copy for LaunchServices / Spotlight.
"$LSREGISTER" -u "$SRC" >/dev/null 2>&1 || true
"$LSREGISTER" -f "$TARGET" >/dev/null 2>&1 || true
mdimport "$TARGET" >/dev/null 2>&1 || true

# Remove the development copy so Spotlight/LaunchServices cannot launch a
# different binary than the installed app (which would reset/invalidate TCC).
if [ "$TARGET" != "$SRC" ]; then
    rm -rf "$SRC"
fi

echo "✅ 已安装：$TARGET"
echo "在「启动台」或聚焦（⌘空格）搜索「HGD远程」即可启动。"
echo "首次启动请允许：屏幕录制、辅助功能、防火墙传入连接、本地网络。"
