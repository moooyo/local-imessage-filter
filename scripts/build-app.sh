#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DISPLAY_NAME="Rewards Filter"
RAW_CONFIG="${1:-Release}"
case "$(echo "$RAW_CONFIG" | tr '[:upper:]' '[:lower:]')" in
    debug)   XCODE_CONFIG="Debug" ;;
    release) XCODE_CONFIG="Release" ;;
    *)       XCODE_CONFIG="$RAW_CONFIG" ;;
esac

DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$DISPLAY_NAME.app"
PROJECT_PATH="$ROOT_DIR/macOS/DealRadar.xcodeproj"
ENTITLEMENTS_FILE="$ROOT_DIR/macOS/App/DealRadar.entitlements"
DERIVED_DIR="$(mktemp -d /tmp/dealradar-build-app.XXXXXX)"
trap 'rm -rf "$DERIVED_DIR"' EXIT

export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"

echo "Building $DISPLAY_NAME ($XCODE_CONFIG) from $PROJECT_PATH..."
xcodebuild build \
    -project "$PROJECT_PATH" \
    -scheme DealRadar \
    -configuration "$XCODE_CONFIG" \
    -destination 'platform=macOS' \
    -derivedDataPath "$DERIVED_DIR" \
    CODE_SIGNING_ALLOWED=NO

BUILT_APP="$DERIVED_DIR/Build/Products/$XCODE_CONFIG/$DISPLAY_NAME.app"
if [[ ! -d "$BUILT_APP" ]]; then
    echo "Error: Built app not found at $BUILT_APP" >&2
    exit 1
fi

mkdir -p "$DIST_DIR"
rm -rf "$APP_BUNDLE" "$DIST_DIR/DealRadar.app"
ditto "$BUILT_APP" "$APP_BUNDLE"

# Resolve a stable signing identity so macOS TCC (Full Disk Access) persists across rebuilds.
SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -F'"' '/Developer ID Application:/ { print $2; exit }')"
fi
if [[ -z "$SIGN_IDENTITY" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -F'"' '/Apple Development:/ { print $2; exit }')"
fi
if [[ -z "$SIGN_IDENTITY" ]]; then
    echo "Warning: No Developer ID or Apple Development certificate found; falling back to ad-hoc signing (TCC permissions will reset on rebuild)."
    SIGN_IDENTITY="-"
fi

echo "Signing with identity: $SIGN_IDENTITY"
if [[ -f "$ENTITLEMENTS_FILE" ]]; then
    codesign --force --deep --options runtime --entitlements "$ENTITLEMENTS_FILE" --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
else
    codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
fi

codesign --verify --deep --strict "$APP_BUNDLE"
echo "Packaged: $APP_BUNDLE"
