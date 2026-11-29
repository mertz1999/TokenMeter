#!/bin/bash
# Build TokenMeter.app — a self-contained macOS menu-bar app bundle.
set -euo pipefail
cd "$(dirname "$0")"

APP="TokenMeter"
BUNDLE="build/${APP}.app"
MACOS="${BUNDLE}/Contents/MacOS"
RES="${BUNDLE}/Contents/Resources"

echo "› Cleaning…"
rm -rf "$BUNDLE"
mkdir -p "$MACOS" "$RES"

echo "› Compiling (arm64 + x86_64 universal)…"
swiftc -O \
  -target arm64-apple-macosx12.0 \
  Sources/main.swift -o "build/${APP}-arm64"
# Try to also build x86_64 for Intel Macs; ignore if SDK lacks it.
if swiftc -O -target x86_64-apple-macosx12.0 Sources/main.swift -o "build/${APP}-x86_64" 2>/dev/null; then
  lipo -create "build/${APP}-arm64" "build/${APP}-x86_64" -output "${MACOS}/${APP}"
  rm -f "build/${APP}-x86_64"
else
  echo "  (x86_64 slice unavailable — building arm64 only)"
  cp "build/${APP}-arm64" "${MACOS}/${APP}"
fi
rm -f "build/${APP}-arm64"

echo "› Adding app icon…"
if [ -f assets/AppIcon.icns ]; then
  cp assets/AppIcon.icns "${RES}/AppIcon.icns"
fi
# Bundle the artwork so the menu-bar button can use it too.
if [ -f assets/icon.png ]; then
  cp assets/icon.png "${RES}/icon.png"
fi

echo "› Writing Info.plist…"
cat > "${BUNDLE}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>            <string>TokenMeter</string>
    <key>CFBundleDisplayName</key>     <string>TokenMeter</string>
    <key>CFBundleIdentifier</key>      <string>com.soha.tokenmeter</string>
    <key>CFBundleVersion</key>         <string>1.0</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleExecutable</key>      <string>TokenMeter</string>
    <key>CFBundleIconFile</key>        <string>AppIcon</string>
    <key>CFBundlePackageType</key>     <string>APPL</string>
    <key>LSMinimumSystemVersion</key>  <string>12.0</string>
    <key>LSUIElement</key>             <true/>
    <key>NSHumanReadableCopyright</key><string>SOHA</string>
</dict>
</plist>
PLIST

echo "› Ad-hoc code signing…"
codesign --force --deep --sign - "$BUNDLE" 2>/dev/null || echo "  (codesign skipped)"

echo "✓ Built: $BUNDLE"
echo "  Run:     open \"$BUNDLE\""
echo "  Install: cp -R \"$BUNDLE\" /Applications/"
