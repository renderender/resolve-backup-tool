#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build/module-cache
sources=()
for source in Sources/DiskBackup/*.swift; do
    [[ "$source" == */DiskBackupApp.swift ]] || sources+=("$source")
done
xcrun swiftc -parse-as-library -swift-version 5 -module-cache-path "$PWD/build/module-cache" \
    "${sources[@]}" Tests/DiskBackupTests/BackupTests.swift -o build/backup-tests
build/backup-tests
