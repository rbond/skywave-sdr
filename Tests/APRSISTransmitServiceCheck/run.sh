#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/aprs-is-transmit-service .build/module-cache
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path .build/module-cache \
 Shared/APRSPacket.swift Shared/APRSReception.swift Shared/APRSMessaging.swift Shared/APRSPosition.swift \
 Shared/APRSISConfiguration.swift Shared/APRSISLineFramer.swift Shared/APRSISOutboundPacket.swift \
 Shared/APRSISTransport.swift Shared/APRSISSession.swift Shared/APRSISAutomaticBeaconing.swift Shared/APRSISBeaconHistory.swift Shared/APRSISConversations.swift Shared/APRSRadioConversations.swift Shared/APRSPacketInput.swift Shared/APRSMessageInbox.swift Shared/APRSConnectionHealth.swift \
 Shared/APRSISTransmitController.swift \
 Tests/APRSISTransmitServiceCheck/main.swift -o .build/aprs-is-transmit-service/check
.build/aprs-is-transmit-service/check
