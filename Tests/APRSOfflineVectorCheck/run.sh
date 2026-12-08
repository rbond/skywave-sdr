#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/aprs-offline-vector-check .build/offline-vector-module-cache
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macos14.0 \
 -module-cache-path .build/offline-vector-module-cache \
 Shared/APRSOfflineVectorTile.swift Tests/APRSOfflineVectorCheck/main.swift \
 -lz -o .build/aprs-offline-vector-check/check
.build/aprs-offline-vector-check/check
