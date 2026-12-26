#!/bin/bash
# Called by build.zig with the actual output object from its dependency graph.
set -euo pipefail
cd "$(dirname "$0")/.."
action=$1
engine=$2
shift 2
build=(swift build -c release)
if [[ $action == timing ]]; then
    # The hooks need a compile flag. Keep these objects away from the app's.
    export SILVERGRAIN_TIMING=1
    build+=(--scratch-path .build/timing)
fi
bin=$("${build[@]}" --show-bin-path)
tool() {
    local name=$1
    shift
    "${build[@]}" --product "$name" -Xlinker "$engine" >&2
    "$bin/$name" "$@"
}

case "$action" in
    test)
        tool KernelBench --check-only
        tool Checks "$@"
        exit ;;
    screenshots) tool Screenshots "$@"; exit ;;
    render) tool RenderPairs "$@"; exit ;;
    bench) tool KernelBench "$@"; exit ;;
    workflow) tool WorkflowBench "$@"; exit ;;
    timing) tool WindowBench "$@"; exit ;;
    app) ;;
    *) exit 2 ;;
esac

"${build[@]}" --product SilvergrainMac
app=.build/Silvergrain.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
xcrun swift Scripts/icon.swift .build/Silvergrain.iconset
iconutil --convert icns .build/Silvergrain.iconset --output .build/Silvergrain.icns
cp .build/Silvergrain.icns "$app/Contents/Resources/Silvergrain.icns"
xcrun swiftc -target arm64-apple-macosx14.0 "$1" "$bin/libSilvergrainMac.a" "$engine" \
    -Xlinker -dead_strip -lsqlite3 -framework Metal -framework AppKit \
    -o "$app/Contents/MacOS/Silvergrain"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.paulbalaji.Silvergrain</string>
  <key>CFBundleName</key><string>Silvergrain</string>
  <key>CFBundleExecutable</key><string>Silvergrain</string>
  <key>CFBundleIconFile</key><string>Silvergrain.icns</string>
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
