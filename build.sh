#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
APP="$PWD/Pocket.app"
# Build dependencies (Python runtime, converter build, Swift cache) live outside this repo.
WORK="${POCKET_WORK:-/Users/edvards/Documents/Codex/2026-09-15/do-a/work}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -module-cache-path "$WORK/swift-cache" Sources/*.swift -o "$APP/Contents/MacOS/Pocket" -framework Cocoa -framework WebKit -framework UniformTypeIdentifiers
rsync -a SketchSource/dist/ "$APP/Contents/Resources/sketch/"
cp SketchSource/node_modules/@tldraw/tldraw/LICENSE.md "$APP/Contents/Resources/TLDRAW-LICENSE"
cp Licenses/Lyrisland-GPL-3.0.txt "$APP/Contents/Resources/LYRISLAND-LICENSE"
cp Resources/*.py "$APP/Contents/Resources/"
rsync -a "$WORK"/runtime/lib/python3.14/site-packages/ "$APP/Contents/Resources/python/"
rsync -a "$WORK"/convert-upstream/dist/ "$APP/Contents/Resources/converter/"
cp "$WORK"/convert-upstream/LICENSE "$APP/Contents/Resources/CONVERTER-LICENSE"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Pocket</string><key>CFBundleIdentifier</key><string>lv.edvards.Pocket</string><key>CFBundleName</key><string>Pocket</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>0.1.0</string><key>LSUIElement</key><true/><key>NSAppleEventsUsageDescription</key><string>Organise your Apple Notes and read or control Spotify playback for synced lyrics.</string><key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
codesign --force --deep --sign - "$APP"
