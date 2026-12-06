#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="HGD远程"
BUNDLE_ID="com.hgd.remote"
CONFIG="${CONFIG:-release}"

echo "==> 编译 ($CONFIG)…"
swift build -c "$CONFIG" --product HGDRemote
BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)/HGDRemote"

APP_DIR="build/$APP_NAME.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/HGDRemote"

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleDisplayName</key><string>HGD远程</string>
    <key>CFBundleName</key><string>HGD远程</string>
    <key>CFBundleExecutable</key><string>HGDRemote</string>
    <key>CFBundleIdentifier</key><string>com.hgd.remote</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.1.0</string>
    <key>CFBundleVersion</key><string>2</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
    <key>NSHumanReadableCopyright</key><string>HGD Remote</string>
    <key>NSLocalNetworkUsageDescription</key><string>用于在同一局域网内建立远程控制连接。</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
</dict>
</plist>
PLIST
printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"

if [ -f Resources/AppIcon.icns ]; then
    cp Resources/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP_DIR/Contents/Info.plist" >/dev/null
fi

codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$APP_DIR" >/dev/null 2>&1 \
    || echo "warning: ad-hoc codesign failed"

echo "==> 完成：$APP_DIR"
