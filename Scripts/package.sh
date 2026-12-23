#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product Silvergrain
bin=$(swift build -c release --show-bin-path)
app=.build/Silvergrain.app
mkdir -p "$app/Contents/MacOS"
cp "$bin/Silvergrain" "$app/Contents/MacOS/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.paulbalaji.Silvergrain</string>
  <key>CFBundleName</key><string>Silvergrain</string>
  <key>CFBundleExecutable</key><string>Silvergrain</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSRemovableVolumesUsageDescription</key><string>Import photographs from a memory card you choose.</string>
</dict>
</plist>
PLIST
codesign --force --sign - "$app"
echo "Built $app"
