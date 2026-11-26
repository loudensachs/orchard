#!/bin/zsh
# Builds Orchard.app in ./build. Sign with a stable identity so the Accessibility grant survives rebuilds:
#   ORCHARD_SIGN="Apple Development: Your Name (TEAMID)" ./build.sh
# Without ORCHARD_SIGN it signs ad hoc, and macOS will ask for Accessibility again after every build.
set -euo pipefail
cd "$(dirname "$0")"
APP=build/Orchard.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/Orchard.icns "$APP/Contents/Resources/"
swiftc -O -swift-version 5 Sources/*.swift -o "$APP/Contents/MacOS/Orchard" -framework Cocoa -framework ApplicationServices -framework SwiftUI -framework UniformTypeIdentifiers
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.loudensachs.orchard</string>
  <key>CFBundleName</key><string>Orchard</string>
  <key>CFBundleIconFile</key><string>Orchard.icns</string>
  <key>CFBundleExecutable</key><string>Orchard</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.3</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign "${ORCHARD_SIGN:--}" "$APP"
echo "built $APP"
