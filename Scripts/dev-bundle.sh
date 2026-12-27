#!/usr/bin/env bash
# Builds OpenWispr and wraps it in an ad-hoc signed macOS .app bundle at
# .build/OpenWispr.app (bundle id com.openwispr.app, macOS 14.2+, arm64).
#
# Uses `xcodebuild` when available so MLX's Metal shader library
# (mlx-swift_Cmlx.bundle/default.metallib) is compiled; plain `swift build`
# cannot build Metal shaders. Falls back to `swift build` if xcodebuild fails.
#
# Usage: Scripts/dev-bundle.sh [debug|release]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}" # debug builds take about twice as long to clean up dictation
cd "$ROOT"

case "$CONFIG" in
    debug) XCODE_CONFIG="Debug" ;;
    release) XCODE_CONFIG="Release" ;;
    *) echo "Unknown configuration: $CONFIG (use debug or release)" >&2; exit 1 ;;
esac

APP="$ROOT/.build/OpenWispr.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

BUILT_WITH_XCODE=0
DERIVED_DATA="$ROOT/.build-xcode"
PRODUCTS="$DERIVED_DATA/Build/Products/$XCODE_CONFIG"

if command -v xcodebuild >/dev/null 2>&1; then
    echo "==> Building with xcodebuild ($XCODE_CONFIG, arm64)"
    if xcodebuild -scheme OpenWispr -configuration "$XCODE_CONFIG" \
        -destination 'platform=macOS,arch=arm64' \
        -derivedDataPath "$DERIVED_DATA" build > "$ROOT/.build/xcodebuild-$CONFIG.log" 2>&1; then
        BUILT_WITH_XCODE=1
    else
        echo "==> xcodebuild failed; see .build/xcodebuild-$CONFIG.log — falling back to swift build (MLX Metal shaders will be missing)" >&2
    fi
fi

if [[ "$BUILT_WITH_XCODE" == "1" ]]; then
    cp "$PRODUCTS/OpenWispr" "$APP/Contents/MacOS/OpenWispr"
    shopt -s nullglob
    for bundle in "$PRODUCTS"/*.bundle; do
        cp -R "$bundle" "$APP/Contents/Resources/"
    done
    shopt -u nullglob
else
    swift build -c "$CONFIG" --product OpenWispr
    BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
    cp "$BIN_DIR/OpenWispr" "$APP/Contents/MacOS/OpenWispr"
    shopt -s nullglob
    for bundle in "$BIN_DIR"/*.bundle; do
        cp -R "$bundle" "$APP/Contents/Resources/"
    done
    shopt -u nullglob
fi

chmod +x "$APP/Contents/MacOS/OpenWispr"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/brand/icon/OpenWispr.icns" "$ROOT/brand/icon/menu-bar.svg" "$APP/Contents/Resources/"
rsync -a --exclude test "$ROOT/Extension/" "$APP/Contents/Resources/MeetExtension/"

if [[ "$BUILT_WITH_XCODE" == "1" && ! -f "$APP/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib" ]]; then
    echo "WARNING: MLX default.metallib missing from the app bundle; Qwen3-4B GPU inference may fail." >&2
fi

# macOS before 26 lacks this Swift library, so the app carries its own copy.
SPAN_LIB="$(dirname "$(xcrun --find swiftc)")/../lib/swift-6.2/macosx/libswiftCompatibilitySpan.dylib"
if [[ -f "$SPAN_LIB" ]]; then
    mkdir -p "$APP/Contents/Frameworks"
    cp "$SPAN_LIB" "$APP/Contents/Frameworks/"
    install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/OpenWispr"
else
    echo "WARNING: libswiftCompatibilitySpan.dylib not found; this build may need macOS 26 or later." >&2
fi

# Sign with a stable local identity so macOS TCC grants (Input Monitoring,
# Accessibility, Microphone) survive rebuilds. Ad-hoc signatures change their
# CDHash on every build, which silently invalidates those grants.
CODESIGN_IDENTITY="${OPEN_WISPR_CODESIGN_IDENTITY:-}"
if [[ -z "$CODESIGN_IDENTITY" ]]; then
    CODESIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -F'"' '/Developer ID Application/ { print $2; exit }')"
fi
if [[ -z "$CODESIGN_IDENTITY" ]]; then
    CODESIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -F'"' '/Apple Development/ { print $2; exit }')"
fi

if [[ -n "$CODESIGN_IDENTITY" ]]; then
    echo "==> Signing with: $CODESIGN_IDENTITY"
    if [[ -d "$APP/Contents/Frameworks" ]]; then
        codesign --force --sign "$CODESIGN_IDENTITY" --timestamp=none "$APP/Contents/Frameworks/"*.dylib
    fi
    codesign --force --sign "$CODESIGN_IDENTITY" --options runtime --timestamp=none \
        --entitlements "$ROOT/Resources/OpenWispr.entitlements" "$APP"
else
    echo "WARNING: no Developer ID / Apple Development identity found; using ad-hoc signing (permission grants will reset on every rebuild)." >&2
    if ! codesign --force --sign - --options runtime --timestamp=none \
        --entitlements "$ROOT/Resources/OpenWispr.entitlements" "$APP" 2>/dev/null; then
        codesign --force --sign - --entitlements "$ROOT/Resources/OpenWispr.entitlements" "$APP"
    fi
fi
codesign --verify --deep --strict --verbose=1 "$APP"

# Install a copy to a visible location so the macOS System Settings "+" picker
# can select it (the .build folder is hidden from file pickers).
if [[ -n "${OPEN_WISPR_INSTALL_DIR:-}" ]]; then
    INSTALL_DIR="$OPEN_WISPR_INSTALL_DIR"
elif [[ -w /Applications ]]; then
    INSTALL_DIR="/Applications"
else
    INSTALL_DIR="$HOME/Applications"
fi
INSTALLED_APP="$INSTALL_DIR/OpenWispr.app"
mkdir -p "$INSTALL_DIR"
rm -rf "$INSTALLED_APP"
ditto "$APP" "$INSTALLED_APP"
echo "Built $APP (configuration: $CONFIG, xcodebuild: $BUILT_WITH_XCODE)"
echo "Installed $INSTALLED_APP — launch this copy so permission entries match it."
