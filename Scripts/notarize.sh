#!/usr/bin/env bash
# Submits dist/OpenWispr-<version>.dmg to Apple notarytool and staples the ticket.
#
# Usage: Scripts/notarize.sh
# Env: NOTARY_PROFILE (keychain profile created with `xcrun notarytool store-credentials`)
#   or APPLE_ID + APPLE_TEAM_ID + APPLE_APP_SPECIFIC_PASSWORD
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
DMG="$ROOT/dist/OpenWispr-${VERSION}.dmg"
[[ -f "$DMG" ]] || { echo "Missing $DMG — run Scripts/build-dmg.sh first." >&2; exit 1; }

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_TEAM_ID:-}" && -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" ]]; then
    xcrun notarytool submit "$DMG" \
        --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" \
        --password "$APPLE_APP_SPECIFIC_PASSWORD" --wait
else
    echo "Set NOTARY_PROFILE or APPLE_ID + APPLE_TEAM_ID + APPLE_APP_SPECIFIC_PASSWORD (O-01)." >&2
    exit 1
fi

echo "==> Stapling notarization ticket"
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
# Stapling changes the file, so the checksum from build-dmg.sh no longer matches.
( cd "$(dirname "$DMG")" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256" )
cat "$DMG.sha256"
echo "Notarized $DMG"
