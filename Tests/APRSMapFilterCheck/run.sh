#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/aprs-map-filter .build/module-cache
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path .build/module-cache \
 Shared/APRSPacket.swift Shared/APRSMapFilter.swift Tests/APRSMapFilterCheck/main.swift \
 -o .build/aprs-map-filter/check
.build/aprs-map-filter/check
