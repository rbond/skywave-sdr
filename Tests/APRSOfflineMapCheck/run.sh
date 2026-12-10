#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/offline-map-store-check .build/module-cache
xcrun swiftc -swift-version 6 -parse-as-library -target arm64-apple-macos14.0 -module-cache-path .build/module-cache \
 Shared/APRSOfflineMapModels.swift Shared/APRSOfflineMapStore.swift Shared/APRSOfflineVectorTile.swift \
 Tests/APRSOfflineMapCheck/HTTPClientChecks.swift Tests/APRSOfflineMapCheck/main.swift -o .build/offline-map-store-check/check
.build/offline-map-store-check/check "$@"
