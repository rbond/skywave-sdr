#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/aprs-mac-map-location .build/module-cache
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path .build/module-cache \
 Shared/APRSPacket.swift Shared/APRSMessaging.swift Shared/APRSPosition.swift Shared/APRSDevicePosition.swift \
 Shared/APRSMacMapLocation.swift Tests/APRSMacMapLocationCheck/main.swift \
 -o .build/aprs-mac-map-location/check
.build/aprs-mac-map-location/check
