#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/aprs-message-parsing .build/module-cache
xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
 Shared/APRSPacket.swift Shared/APRSPacketInput.swift Shared/APRSMessaging.swift Shared/APRSRadioConversations.swift Shared/APRSMessageInbox.swift Shared/APRSConnectionHealth.swift \
 Tests/APRSMessageParsingCheck/main.swift -o .build/aprs-message-parsing/check
.build/aprs-message-parsing/check "$@"
