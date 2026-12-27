#!/usr/bin/env bash
# Builds a signed (Developer ID when available, otherwise ad-hoc) release .app and
# packages it as dist/OpenWispr-<version>.dmg with a SHA-256 checksum.
#
# Usage: Scripts/build-dmg.sh
# Env: DEVELOPER_ID_APPLICATION (optional, e.g. "Developer ID Application: Name (TEAMID)")
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
DIST="$ROOT/dist"
APP="$ROOT/.build/OpenWispr.app"
STAGING="$ROOT/.build/dmg-staging"
DMG="$DIST/OpenWispr-${VERSION}.dmg"

echo "==> Building release .app (version $VERSION, arm64 macOS 14.2+)"
"$ROOT/Scripts/dev-bundle.sh" release

if [[ -n "${DEVELOPER_ID_APPLICATION:-}" ]]; then
    echo "==> Signing with Developer ID: $DEVELOPER_ID_APPLICATION"
    codesign --force --deep --options runtime --timestamp \
        --entitlements "$ROOT/Resources/OpenWispr.entitlements" \
        --sign "$DEVELOPER_ID_APPLICATION" "$APP"
    codesign --verify --deep --strict --verbose=2 "$APP"
else
    echo "==> DEVELOPER_ID_APPLICATION not set; keeping ad-hoc signature (local build only)"
fi

echo "==> Packaging $DMG"
rm -rf "$STAGING"
mkdir -p "$STAGING" "$DIST"
cp -R "$APP" "$STAGING/OpenWispr.app"
ln -s /Applications "$STAGING/Applications"
rm -f "$DMG" "$DMG.sha256"
if ! hdiutil create -volname "OpenWispr" -srcfolder "$STAGING" -ov -format UDZO "$DMG" >/dev/null 2>&1; then
    sleep 2
    hdiutil create -volname "OpenWispr" -srcfolder "$STAGING" -ov -format UDZO "$DMG" >/dev/null
fi
rm -rf "$STAGING"
if [[ -n "${DEVELOPER_ID_APPLICATION:-}" ]]; then
    codesign --force --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$DMG"
fi

( cd "$DIST" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256" )
echo "Built $DMG"
cat "$DMG.sha256"
