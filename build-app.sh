#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="${1:-build/Resolve Backup Tool.app}"
iconset="build/DiskBackup.iconset"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "build/module-cache" "$iconset"
for points in 16 32 128 256 512; do
    sips -z "$points" "$points" Assets/DiskBackup.png --out "$iconset/icon_${points}x${points}.png" >/dev/null
    pixels=$((points * 2))
    sips -z "$pixels" "$pixels" Assets/DiskBackup.png --out "$iconset/icon_${points}x${points}@2x.png" >/dev/null
done
xcrun swift -module-cache-path "$PWD/build/module-cache" Assets/PackIcon.swift "$iconset" "$app/Contents/Resources/DiskBackup.icns"
cp Assets/DiskBackup.png "$app/Contents/Resources/DiskBackup.png"
cp Info.plist "$app/Contents/Info.plist"
xcrun swiftc -O -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx13.0" \
    -sdk "$(xcrun --sdk macosx --show-sdk-path)" -module-cache-path "$PWD/build/module-cache" \
    Sources/DiskBackup/*.swift -o "$app/Contents/MacOS/DiskBackup"
codesign --force --sign - "$app"
