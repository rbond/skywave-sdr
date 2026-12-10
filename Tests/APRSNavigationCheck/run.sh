#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/aprs-navigation .build/module-cache
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path .build/module-cache \
 Shared/APRSPacket.swift Shared/APRSMessaging.swift Shared/APRSSentBeaconHistory.swift Shared/APRSPosition.swift Shared/APRSBeaconNavigation.swift \
 Shared/APRSConnectionHealth.swift Shared/APRSRadioConversations.swift Shared/APRSPacketInput.swift Shared/APRSMessageInbox.swift SkywaveSDR/APRSBeaconTransmitter.swift SkywaveSDR/SkywaveLog.swift \
 Tests/APRSNavigationCheck/main.swift Tests/APRSNavigationCheck/BeaconReviewChecks.swift -o .build/aprs-navigation/check
.build/aprs-navigation/check
