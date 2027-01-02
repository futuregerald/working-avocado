#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
JATELO_DIR="${JATELO_DIR:-$ROOT_DIR/../jatelo}"
JATELO_DIR="$(cd "$JATELO_DIR" && pwd)"

ICON_ICNS="$ROOT_DIR/assets/icon/AppIcon.icns"
if [[ ! -f "$ICON_ICNS" ]]; then
  "$ROOT_DIR/scripts/build_icon.sh"
fi

APP_VERSION="1.1.0"
if [[ -f "$ROOT_DIR/VERSION" ]]; then
  APP_VERSION="$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")"
fi

JATELO_DIR="$JATELO_DIR" "$ROOT_DIR/scripts/build.sh" --release

APP_DIR="$ROOT_DIR/build/Working Avocado.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$ROOT_DIR/build/working-avocado" "$APP_DIR/Contents/MacOS/working-avocado"
chmod +x "$APP_DIR/Contents/MacOS/working-avocado"
cp "$ICON_ICNS" "$APP_DIR/Contents/Resources/AppIcon.icns"

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleDisplayName</key>
	<string>Working Avocado</string>
	<key>CFBundleExecutable</key>
	<string>working-avocado</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>CFBundleIdentifier</key>
	<string>io.workingavocado.desktop</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>Working Avocado</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>${APP_VERSION}</string>
	<key>CFBundleVersion</key>
	<string>${APP_VERSION}</string>
	<key>LSMinimumSystemVersion</key>
	<string>13.0</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSMicrophoneUsageDescription</key>
	<string>Working Avocado uses the microphone for local push-to-talk dictation in Ask Avocado.</string>
</dict>
</plist>
PLIST

plutil -lint "$APP_DIR/Contents/Info.plist"
if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  codesign --force --deep --sign "$CODESIGN_IDENTITY" --identifier io.workingavocado.desktop "$APP_DIR"
  codesign --verify --strict "$APP_DIR"
  echo "Signed $APP_DIR with identity: $CODESIGN_IDENTITY"
fi
echo "Bundled $APP_DIR"
