#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
payload="build/Resolve Backup Tool.app"
setup="build/Install Resolve Backup Tool.app"
./build-app.sh "$payload"
mkdir -p "$setup/Contents/MacOS" "$setup/Contents/Resources"
cp Setup/Info.plist "$setup/Contents/Info.plist"
for key in CFBundleShortVersionString CFBundleVersion LSMinimumSystemVersion; do
    value=$(/usr/libexec/PlistBuddy -c "Print $key" "$payload/Contents/Info.plist")
    /usr/libexec/PlistBuddy -c "Set $key $value" "$setup/Contents/Info.plist"
done
cp "$payload/Contents/Resources/DiskBackup.icns" "$setup/Contents/Resources/"
cp Assets/DiskBackup.png "$setup/Contents/Resources/SetupIcon.png"
rm -rf "$setup/Contents/Resources/Resolve Backup Tool.app"
ditto "$payload" "$setup/Contents/Resources/Resolve Backup Tool.app"
xcrun swiftc -O -parse-as-library -swift-version 5 -target arm64-apple-macosx13.0 \
    -sdk "$(xcrun --sdk macosx --show-sdk-path)" -module-cache-path "$PWD/build/module-cache" \
    Setup/*.swift -o "$setup/Contents/MacOS/Setup"
codesign --force --sign - "$setup"
codesign --verify --deep --strict "$setup"
