#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/aprs-data-check .build/module-cache
xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
  Shared/APRSPacket.swift Shared/APRSMessaging.swift Shared/APRSDataViewsModel.swift \
  Tests/APRSDataViewsCheck/main.swift -o .build/aprs-data-check/check
.build/aprs-data-check/check
