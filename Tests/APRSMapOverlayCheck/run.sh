#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/aprs-map-overlay .build/module-cache
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path .build/module-cache \
 Shared/APRSPacket.swift Shared/APRSMapFilter.swift Shared/APRSMapOverlay.swift \
 Tests/APRSMapOverlayCheck/main.swift -o .build/aprs-map-overlay/check
.build/aprs-map-overlay/check
