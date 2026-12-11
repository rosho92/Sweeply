#!/bin/bash
# Builds Sweeply.app in this folder. Needs Xcode or the Command Line Tools
# (install with: xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release --arch arm64 --arch x86_64   # universal: Apple silicon + Intel
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Sweeply"

APP="Sweeply.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/Sweeply"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Sweeply</string>
  <key>CFBundleIdentifier</key><string>local.sweeply</string>
  <key>CFBundleExecutable</key><string>Sweeply</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.3</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
# Sign with the local certificate from make-signing-cert.sh if it exists, so
# permissions like Full Disk Access survive rebuilds. Otherwise sign ad-hoc,
# which works but makes macOS treat every build as a new app.
IDENTITY="Sweeply Local Signing"
if security find-identity -p codesigning 2>/dev/null | grep -q "$IDENTITY"; then
  codesign --force --sign "$IDENTITY" "$APP"
else
  codesign --force --sign - "$APP"
  echo "Note: signed ad-hoc. Run ./make-signing-cert.sh once so Full Disk Access survives rebuilds."
fi
echo "Built $(pwd)/$APP  (open it with: open $APP)"
