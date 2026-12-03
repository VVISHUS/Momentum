#!/bin/bash
# Builds Momentum.app into ./dist. Usage: ./build.sh [--install | --set-key]
#   --install  copies the app to /Applications
#   --set-key  saves GEMINI_API_KEY from .env into the Keychain (no build)
set -euo pipefail
cd "$(dirname "$0")"

# Load local settings from .env if present (see .env.example).
if [ -f .env ]; then set -a; . ./.env; set +a; fi
[ -n "${SDKROOT:-}" ] || unset SDKROOT

# --set-key: store GEMINI_API_KEY from .env in the Keychain, where the app reads it.
if [ "${1:-}" = "--set-key" ]; then
  [ -n "${GEMINI_API_KEY:-}" ] || { echo "GEMINI_API_KEY is empty in .env"; exit 1; }
  security add-generic-password -U -s Momentum -a gemini-api-key -w "$GEMINI_API_KEY"
  echo "Gemini key saved to Keychain (service Momentum)."; exit 0
fi

# Command Line Tools (no Xcode) lack the SwiftUI macro plugin required by the newest SDK,
# so build against an SDK where @State is still a plain property wrapper.
if [ -z "${SDKROOT:-}" ]; then
  for sdk in MacOSX26.5.sdk MacOSX26.sdk; do
    if [ -d "/Library/Developer/CommandLineTools/SDKs/$sdk" ]; then
      export SDKROOT="/Library/Developer/CommandLineTools/SDKs/$sdk"; break
    fi
  done
fi
echo "Using SDK: ${SDKROOT:-default}"

swift build -c release 2>&1 | grep -v "search path .* not found" || true
BIN="$(swift build -c release --show-bin-path)/Momentum"
[ -x "$BIN" ] || { echo "Build failed"; exit 1; }

APP="dist/Momentum.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Momentum"

# Icon
ICON_TMP="$(mktemp -d)"
swift scripts/make_icon.swift "$ICON_TMP/icon.png" 2>/dev/null
ISET="$ICON_TMP/AppIcon.iconset"; mkdir -p "$ISET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$ICON_TMP/icon.png" --out "$ISET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$ICON_TMP/icon.png" --out "$ISET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ISET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICON_TMP"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Momentum</string>
  <key>CFBundleDisplayName</key><string>Momentum</string>
  <key>CFBundleIdentifier</key><string>local.momentum.tracker</string>
  <key>CFBundleExecutable</key><string>Momentum</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null 2>&1
echo "Built $APP"

LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
if [ "${1:-}" = "--install" ]; then
  pkill -f "Momentum.app/Contents/MacOS/Momentum" 2>/dev/null && sleep 1 || true  # data is saved on every change
  rm -rf /Applications/Momentum.app
  cp -R "$APP" /Applications/
  # Keep a single copy on the Mac so Launchpad/Apps and Spotlight show Momentum only once.
  "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
  rm -rf "$APP"
  "$LSREGISTER" -f /Applications/Momentum.app >/dev/null 2>&1 || true
  echo "Installed to /Applications/Momentum.app (build copy removed)"
fi
