#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/aprs-is-beacon-history .build/module-cache
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path .build/module-cache \
 Shared/APRSPacket.swift Shared/APRSReception.swift Shared/APRSMessaging.swift Shared/APRSPosition.swift \
 Shared/APRSISConfiguration.swift Shared/APRSISOutboundPacket.swift Shared/APRSISBeaconHistory.swift \
 Tests/APRSISBeaconHistoryCheck/main.swift -o .build/aprs-is-beacon-history/check
.build/aprs-is-beacon-history/check
