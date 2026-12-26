#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DISPLAY_NAME="Rewards Filter"
RAW_CONFIG="Release"
INSTALL_TO_APPS="${INSTALL_TO_APPLICATIONS:-0}"

usage() {
    cat <<'EOF'
Usage: ./scripts/build-app.sh [Debug|Release] [--install|-i]

Options:
  Debug|Release   Xcode build configuration (default: Release)
  --install, -i   Quit any running app, install signed bundle to /Applications, verify signature, and clean up dist/
  --help, -h      Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --install|-i)
            INSTALL_TO_APPS=1
            shift
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        -*)
            echo "Error: Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
        *)
            RAW_CONFIG="$1"
            shift
            ;;
    esac
done

case "$(echo "$RAW_CONFIG" | tr '[:upper:]' '[:lower:]')" in
    debug)   XCODE_CONFIG="Debug" ;;
    release) XCODE_CONFIG="Release" ;;
    *)       XCODE_CONFIG="$RAW_CONFIG" ;;
esac

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$DISPLAY_NAME.app"
PROJECT_PATH="$ROOT_DIR/macOS/DealRadar.xcodeproj"
ENTITLEMENTS_FILE="$ROOT_DIR/macOS/App/DealRadar.entitlements"
DERIVED_DIR="$(mktemp -d /tmp/dealradar-build-app.XXXXXX)"
BUILT_APP="$DERIVED_DIR/Build/Products/$XCODE_CONFIG/$DISPLAY_NAME.app"
cleanup() {
    # xcodebuild registers the temp product with LaunchServices; unregister it before deleting.
    if [[ -d "$BUILT_APP" ]]; then
        "$LSREGISTER" -u "$BUILT_APP" >/dev/null 2>&1 || true
    fi
    rm -rf "$DERIVED_DIR"
}
trap cleanup EXIT

export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"

echo "Building $DISPLAY_NAME ($XCODE_CONFIG) from $PROJECT_PATH..."
xcodebuild build \
    -project "$PROJECT_PATH" \
    -scheme DealRadar \
    -configuration "$XCODE_CONFIG" \
    -destination 'platform=macOS' \
    -derivedDataPath "$DERIVED_DIR" \
    CODE_SIGNING_ALLOWED=NO

if [[ ! -d "$BUILT_APP" ]]; then
    echo "Error: Built app not found at $BUILT_APP" >&2
    exit 1
fi

if [[ "$INSTALL_TO_APPS" == "1" ]]; then
    SIGN_TARGET="$BUILT_APP"
else
    mkdir -p "$DIST_DIR"
    rm -rf "$APP_BUNDLE" "$DIST_DIR/DealRadar.app"
    ditto "$BUILT_APP" "$APP_BUNDLE"
    SIGN_TARGET="$APP_BUNDLE"
fi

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
    codesign --force --deep --options runtime --entitlements "$ENTITLEMENTS_FILE" --sign "$SIGN_IDENTITY" "$SIGN_TARGET"
else
    codesign --force --deep --sign "$SIGN_IDENTITY" "$SIGN_TARGET"
fi

codesign --verify --deep --strict "$SIGN_TARGET"

if [[ "$INSTALL_TO_APPS" == "1" ]]; then
    INSTALLED_APP="/Applications/$DISPLAY_NAME.app"
    osascript -e "tell application \"$DISPLAY_NAME\" to quit" 2>/dev/null || true
    sleep 0.5
    rm -rf "$INSTALLED_APP"
    ditto "$SIGN_TARGET" "$INSTALLED_APP"
    codesign --verify --deep --strict "$INSTALLED_APP"

    # Remove any leftover dist/ bundle so Spotlight and LaunchServices only register /Applications.
    for stale_app in "$APP_BUNDLE" "$DIST_DIR/DealRadar.app"; do
        if [[ -d "$stale_app" ]]; then
            "$LSREGISTER" -u "$stale_app" >/dev/null 2>&1 || true
            rm -rf "$stale_app"
        fi
    done

    echo "Installed: $INSTALLED_APP"
else
    echo "Packaged: $APP_BUNDLE"
fi
