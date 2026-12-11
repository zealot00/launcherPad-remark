#!/bin/bash
# Builds Classic Launchpad and assembles a double-clickable .app bundle.
#
# The bundle carries LSUIElement=1 so the launcher stays in the menu bar
# instead of adding an icon to the Dock, exactly like the Launchpad it
# replaces.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
APP="$ROOT/build/ClassicLaunchpad.app"

cd "$ROOT"

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG" --disable-sandbox

BIN="$(swift build -c "$CONFIG" --show-bin-path)/ClassicLaunchpad"
if [ ! -f "$BIN" ]; then
    echo "error: binary not found at $BIN" >&2
    exit 1
fi

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ClassicLaunchpad"

# The application icon: the master image and the .icns are drawn by
# Scripts/make_icon.swift, the .icns is what the bundle carries.
ICON_SOURCE="$ROOT/Icons/AppIcon.icns"
if [ ! -f "$ICON_SOURCE" ]; then
    echo "==> drawing the application icon"
    swift "$ROOT/Scripts/make_icon.swift" "$ROOT/Icons"
    iconutil -c icns "$ROOT/Icons/AppIcon.iconset" -o "$ICON_SOURCE"
fi
cp "$ICON_SOURCE" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>Classic Launchpad</string>
    <key>CFBundleDisplayName</key>
    <string>Classic Launchpad</string>
    <key>CFBundleIdentifier</key>
    <string>com.zealot.classiclaunchpad</string>
    <key>CFBundleExecutable</key>
    <string>ClassicLaunchpad</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <!-- The application icon: a drawn Launchpad grid, see Scripts/make_icon.swift. -->
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <!-- Menu bar only: no Dock icon, no app switcher entry. -->
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
</dict>
</plist>
PLIST

# Ad-hoc signature so Gatekeeper treats the bundle as a stable app identity.
codesign --force --deep --sign - "$APP" 2>/dev/null || \
    echo "warning: ad-hoc codesign failed, the app still runs locally"

echo "==> built $APP"
echo "    run it with:  open \"$APP\""
