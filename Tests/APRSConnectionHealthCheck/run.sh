#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/aprs-connection-health .build/module-cache
xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
 Shared/APRSPacket.swift Shared/APRSMessaging.swift Shared/APRSRadioConversations.swift Shared/APRSPacketInput.swift Shared/APRSMessageInbox.swift Shared/APRSConnectionHealth.swift \
 Tests/APRSConnectionHealthCheck/main.swift -o .build/aprs-connection-health/check
.build/aprs-connection-health/check
