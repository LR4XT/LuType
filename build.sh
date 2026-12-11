#!/bin/bash
set -euo pipefail

cd -- "$(dirname -- "$0")"
project_dir="$PWD"
stage_dir="$(mktemp -d "${TMPDIR:-/tmp}/lutype-build.XXXXXX")"
trap 'rm -rf -- "$stage_dir"' EXIT
bundle="$stage_dir/LuType.app"

mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$project_dir/dist"
cp Resources/Info.plist "$bundle/Contents/Info.plist"
cp Resources/AppIcon.icns "$bundle/Contents/Resources/AppIcon.icns"
plutil -lint "$bundle/Contents/Info.plist"

for architecture in arm64 x86_64; do
    xcrun swiftc -O -warnings-as-errors \
        -target "$architecture-apple-macos13.0" \
        -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
        -module-cache-path "$stage_dir/module-cache" \
        -module-name LuType Sources/*.swift -o "$stage_dir/LuType-$architecture"
done

xcrun lipo -create "$stage_dir/LuType-arm64" "$stage_dir/LuType-x86_64" \
    -output "$bundle/Contents/MacOS/LuType"
codesign --sign - "$bundle"
codesign --verify --deep --strict "$bundle"
ditto -c -k --keepParent "$bundle" "$stage_dir/LuType-macOS.zip"

if [[ -e dist/LuType.app ]]; then
    mv dist/LuType.app "$stage_dir/previous-LuType.app"
fi
mv "$bundle" dist/LuType.app
mv -f "$stage_dir/LuType-macOS.zip" dist/LuType-macOS.zip
printf '%s\n' "$project_dir/dist/LuType.app" "$project_dir/dist/LuType-macOS.zip"
