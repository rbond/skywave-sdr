#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/aprs-is-map-feed .build/module-cache
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path .build/module-cache \
 Shared/APRSPacket.swift Shared/APRSISConfiguration.swift \
 Shared/APRSISMapFeedArea.swift Shared/APRSISActivityRoute.swift \
 Tests/APRSISMapFeedCheck/main.swift -o .build/aprs-is-map-feed/check
.build/aprs-is-map-feed/check
