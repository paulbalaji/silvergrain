#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
case "$*" in
  "")
    swift build -c release --product Silvergrain
    bin=$(swift build -c release --show-bin-path)
    app=.build/Silvergrain.app
    ;;
  --zig)
    bin=$(Scripts/zig.sh build-app)
    app=.build/zig/Silvergrain.app
    ;;
  *) echo 'Usage: Scripts/package.sh [--zig]' >&2; exit 2 ;;
esac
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
  <key>UTExportedTypeDeclarations</key>
  <array><dict>
    <key>UTTypeIdentifier</key><string>com.paulbalaji.silvergrain.project</string>
    <key>UTTypeDescription</key><string>Silvergrain Project</string>
    <key>UTTypeConformsTo</key><array><string>public.data</string></array>
    <key>UTTypeTagSpecification</key><dict>
      <key>public.filename-extension</key><array><string>silvergrain</string></array>
    </dict>
  </dict></array>
  <key>CFBundleDocumentTypes</key>
  <array><dict>
    <key>CFBundleTypeName</key><string>Silvergrain Project</string>
    <key>CFBundleTypeRole</key><string>Editor</string>
    <key>LSHandlerRank</key><string>Owner</string>
    <key>LSItemContentTypes</key><array><string>com.paulbalaji.silvergrain.project</string></array>
  </dict></array>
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
