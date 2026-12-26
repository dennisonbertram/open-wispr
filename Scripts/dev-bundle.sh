#!/usr/bin/env bash
# Builds the SwiftPM executable and wraps it in an ad-hoc signed macOS .app bundle
# at .build/OpenWispr.app (bundle id com.openwispr.app, macOS 14.2+, arm64).
#
# Usage: Scripts/dev-bundle.sh [debug|release]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-debug}"
cd "$ROOT"

swift build -c "$CONFIG" --product OpenWispr
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

APP="$ROOT/.build/OpenWispr.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/OpenWispr" "$APP/Contents/MacOS/OpenWispr"
chmod +x "$APP/Contents/MacOS/OpenWispr"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"

# SwiftPM resource bundles (model-manifest.json lives in OpenWispr_OpenWisprCore.bundle).
shopt -s nullglob
for bundle in "$BIN_DIR"/*.bundle; do
    cp -R "$bundle" "$APP/Contents/Resources/"
done
shopt -u nullglob

# Ad-hoc sign with hardened runtime + entitlements (local dev; Developer ID in release).
if ! codesign --force --sign - --options runtime --timestamp=none \
    --entitlements "$ROOT/Resources/OpenWispr.entitlements" "$APP" 2>/dev/null; then
    codesign --force --sign - --entitlements "$ROOT/Resources/OpenWispr.entitlements" "$APP"
fi

echo "Built $APP (configuration: $CONFIG)"
