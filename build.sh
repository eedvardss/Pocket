#!/bin/bash
# Builds Pocket.app from source. Everything it needs is in this folder:
#   Sources/            Swift app (swift build)
#   ConverterSource/dist built converter page (see README)
#   vendor/python       pinned Python packages (scripts/vendor-python.sh)
set -euo pipefail
cd "$(dirname "$0")"

need() {
    if [ ! -e "$1" ]; then
        echo "Missing $1 — $2" >&2
        exit 1
    fi
}
need ConverterSource/dist "build it with: (cd ConverterSource && bun install && bun node_modules/vite/bin/vite.js build)"
need vendor/python "run scripts/vendor-python.sh"

swift build -c release --product Pocket
swift build -c release --product pocket-mcp
BIN="$(swift build -c release --show-bin-path)/Pocket"
MCP="$(swift build -c release --show-bin-path)/pocket-mcp"

APP="$PWD/Pocket.app"
RES="$APP/Contents/Resources"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$RES"

cp "$BIN" "$APP/Contents/MacOS/Pocket"
# Pocket's tools for AI assistants (see README › Use Pocket from AI assistants).
cp "$MCP" "$APP/Contents/MacOS/pocket-mcp"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/download.py "$RES/"
rsync -a Resources/Fonts/ "$RES/Fonts/"
rsync -a ConverterSource/dist/ "$RES/converter/"
rsync -a --exclude __pycache__ vendor/python/ "$RES/python/"
cp LICENSE "$RES/LICENSE"
cp Licenses/CaveatBrush-OFL.txt "$RES/CAVEATBRUSH-LICENSE"
cp Licenses/perfect-freehand-MIT.txt "$RES/PERFECT-FREEHAND-LICENSE"
cp Licenses/Lyrisland-GPL-3.0.txt "$RES/LYRISLAND-LICENSE"
cp ConverterSource/LICENSE "$RES/CONVERTER-LICENSE"

# Ad-hoc signature for local use; not notarised for distribution. The MCP command is signed first, as the
# app's signature covers it.
codesign --force --sign - "$APP/Contents/MacOS/pocket-mcp"
codesign --force --sign - "$APP"
echo "Built $APP"
