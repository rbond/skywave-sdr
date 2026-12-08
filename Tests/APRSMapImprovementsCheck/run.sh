#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/aprs-map-improvements .build/module-cache
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path .build/module-cache \
 Shared/APRSPacket.swift Shared/APRSMapFilter.swift Shared/APRSMapOverlay.swift \
 Tests/APRSMapImprovementsCheck/main.swift -o .build/aprs-map-improvements/check
.build/aprs-map-improvements/check
