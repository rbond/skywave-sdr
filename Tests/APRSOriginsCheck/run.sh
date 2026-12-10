#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/aprs-origins .build/module-cache
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path .build/module-cache \
 Shared/APRSPacket.swift Shared/APRSMessaging.swift Shared/APRSConnectionHealth.swift \
 Shared/APRSRadioConversations.swift Shared/APRSPacketInput.swift Shared/APRSMessageInbox.swift Shared/APRSReception.swift Tests/APRSOriginsCheck/main.swift -o .build/aprs-origins/check
.build/aprs-origins/check
