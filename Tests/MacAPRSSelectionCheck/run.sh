#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/mac-aprs-selection .build/module-cache
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path .build/module-cache \
 Shared/APRSPacket.swift Shared/APRSMessaging.swift Shared/APRSPacketInput.swift \
 SkywaveSDR/MacAPRSSelection.swift Tests/MacAPRSSelectionCheck/main.swift -o .build/mac-aprs-selection/check
.build/mac-aprs-selection/check
