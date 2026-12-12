#!/bin/bash
# Builds a release binary and wraps it in an ad-hoc signed MacSniffer.app under build/.
# `--universal` builds for Apple silicon and Intel, as releases do. The version comes from macos/VERSION.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHS=()
if [ "${1:-}" = "--universal" ]; then ARCHS=(--arch arm64 --arch x86_64); fi
VERSION="$(cat macos/VERSION)"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$ ]] || { echo "Bad version in macos/VERSION: $VERSION" >&2; exit 1; }

swift build -c release ${ARCHS[@]+"${ARCHS[@]}"}
BIN="$(swift build -c release ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)/MacSniffer"

APP="build/MacSniffer.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/MacSniffer"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key><array><string>en</string><string>ru</string></array>
    <key>CFBundleExecutable</key><string>MacSniffer</string>
    <key>CFBundleIdentifier</key><string>dev.macsniffer.app</string>
    <key>CFBundleName</key><string>MacSniffer</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# The UI strings live in code (Localization.swift); the .lproj folders tell AppKit which languages the app
# speaks, so its standard menus and the per-app language setting in System Settings follow.
for lang in en ru; do
    mkdir -p "$APP/Contents/Resources/$lang.lproj"
    printf '"CFBundleName" = "MacSniffer";\n' > "$APP/Contents/Resources/$lang.lproj/InfoPlist.strings"
done

codesign --force --sign - "$APP"
echo "$(pwd)/$APP"
