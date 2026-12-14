#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
EXECUTABLE_NAME="DealRadar"
DISPLAY_NAME="Rewards Filter"
BUILD_CONFIG="${1:-release}"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$DISPLAY_NAME.app"

export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"

echo "Building $DISPLAY_NAME ($BUILD_CONFIG)..."
swift build -c "$BUILD_CONFIG" --package-path "$ROOT_DIR"

BIN_PATH="$ROOT_DIR/.build/$BUILD_CONFIG/$EXECUTABLE_NAME"
rm -rf "$APP_BUNDLE" "$DIST_DIR/DealRadar.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$EXECUTABLE_NAME"

if [[ -f "$ROOT_DIR/assets/AppIcon.icns" ]]; then
    cp "$ROOT_DIR/assets/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

# Copy SwiftPM resource bundles (e.g., DealRadar_DealRadarCore.bundle) into Contents/Resources/,
# which is Bundle.main.resourceURL checked first by SwiftPM's generated Bundle.module accessor.
for RESOURCE_BUNDLE in "$ROOT_DIR/.build/$BUILD_CONFIG"/*.bundle; do
    if [[ -d "$RESOURCE_BUNDLE" ]]; then
        cp -R "$RESOURCE_BUNDLE" "$APP_BUNDLE/Contents/Resources/"
    fi
done

cat > "$APP_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>Rewards Filter</string>
    <key>CFBundleExecutable</key>
    <string>DealRadar</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>dev.moooyo.rewardsfilter</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Rewards Filter</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Rewards Filter 需要访问局域网以连接你配置的本机 AI 或 NAS WebDAV 同步服务。</string>
</dict>
</plist>
PLIST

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
ENTITLEMENTS_FILE="$ROOT_DIR/scripts/DealRadar.macOS.entitlements"
PROFILE_PATH="${PROVISIONING_PROFILE:-$ROOT_DIR/scripts/DealRadar.macOS.provisionprofile}"

if [[ "$SIGN_IDENTITY" != "-" && -f "$PROFILE_PATH" && -f "$ENTITLEMENTS_FILE" ]]; then
    cp "$PROFILE_PATH" "$APP_BUNDLE/Contents/embedded.provisionprofile"
    echo "Embedding provisioning profile & CloudKit entitlements: $PROFILE_PATH"
    codesign --force --deep --entitlements "$ENTITLEMENTS_FILE" --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
else
    if [[ "$SIGN_IDENTITY" != "-" ]]; then
        echo "Note: Signing without CloudKit entitlements (place a macOS provisioning profile at scripts/DealRadar.macOS.provisionprofile or set PROVISIONING_PROFILE to enable iCloud sync)."
    fi
    codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
fi
echo "Packaged: $APP_BUNDLE"
