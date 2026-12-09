#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/aprs-is-transmit .build/module-cache
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path .build/module-cache \
 Shared/APRSPacket.swift Shared/APRSReception.swift Shared/APRSMessaging.swift \
 Shared/APRSISConfiguration.swift Shared/APRSISOutboundPacket.swift Shared/APRSISLineFramer.swift \
 Shared/APRSISTransport.swift Shared/APRSISSession.swift Tests/APRSISTransmitCheck/main.swift \
 -o .build/aprs-is-transmit/check
.build/aprs-is-transmit/check
