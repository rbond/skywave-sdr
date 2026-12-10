#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/aprs-mac-message-review .build/module-cache
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path .build/module-cache \
 Shared/APRSPacket.swift Shared/APRSReception.swift Shared/APRSMessaging.swift \
 SkywaveSDR/APRSMacMessageReview.swift Tests/APRSMacMessageReviewCheck/main.swift \
 -o .build/aprs-mac-message-review/check
.build/aprs-mac-message-review/check
