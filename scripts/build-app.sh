#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> Building release binaries for Apple Silicon (arm64)..."
swift build -c release --arch arm64

BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
APP_DIR="$ROOT_DIR/build/RouterMonitor.app"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$BIN_DIR/RouterMonitorApp" "$APP_DIR/Contents/MacOS/RouterMonitor"
cp "$BIN_DIR/routermonitor-cli" "$ROOT_DIR/build/routermonitor-cli"

# Copy SwiftPM resource bundle + raw index.html fallback
if [ -d "$BIN_DIR/RouterMonitorMac_RouterMonitorApp.bundle" ]; then
  cp -R "$BIN_DIR/RouterMonitorMac_RouterMonitorApp.bundle" "$APP_DIR/Contents/Resources/"
fi
cp "$ROOT_DIR/Sources/RouterMonitorApp/Resources/index.html" "$APP_DIR/Contents/Resources/index.html"
if [ -f "$ROOT_DIR/Sources/RouterMonitorApp/Resources/AppIcon.icns" ]; then
  cp "$ROOT_DIR/Sources/RouterMonitorApp/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>pl</string>
    <key>CFBundleExecutable</key>
    <string>RouterMonitor</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>pl.pokjump.routermonitor</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Router Monitor</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.0.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Router Monitor łączy się z panelem routera i udostępnia podgląd telefonom w tej samej sieci.</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
    </dict>
</dict>
</plist>
PLIST

# A real certificate keeps macOS permissions (Keychain, local network, notifications) across rebuilds;
# with an ad-hoc signature macOS sees every build as a different app and asks again.
IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*) \([0-9A-F]\{40\}\) "Apple Development.*/\1/p' | head -1)}"
echo "==> Signing RouterMonitor.app (${IDENTITY:-ad-hoc})..."
codesign --force --deep --sign "${IDENTITY:--}" "$APP_DIR"
codesign --verify --strict "$APP_DIR"

echo "==> Done!"
echo "    App bundle: $APP_DIR"
echo "    CLI binary: $ROOT_DIR/build/routermonitor-cli"
