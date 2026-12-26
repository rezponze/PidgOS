#!/bin/zsh
# Builds PidgOS.app into ./build
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=build/PidgOS.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/PidgOS "$APP/Contents/MacOS/PidgOS"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Bundle Pidgin's stock sounds if Pidgin is installed (Homebrew)
for d in /opt/homebrew/share/sounds/purple /usr/local/share/sounds/purple; do
  if [[ -d $d ]]; then mkdir -p "$APP/Contents/Resources/sounds"; cp "$d"/*.wav "$APP/Contents/Resources/sounds/"; break; fi
done
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>PidgOS</string>
  <key>CFBundleDisplayName</key><string>PidgOS</string>
  <key>CFBundleIdentifier</key><string>local.pidgos.PidgOS</string>
  <key>CFBundleExecutable</key><string>PidgOS</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.social-networking</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null
echo "Built $APP"
