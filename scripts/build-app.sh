#!/bin/bash
# Builds a release binary and assembles an ad-hoc signed TouchWheel.app in build/.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)/TouchWheel"

APP=build/TouchWheel.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/TouchWheel"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
codesign --verify "$APP"
echo "Built $APP"
