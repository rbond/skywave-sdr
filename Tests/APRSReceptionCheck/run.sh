#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/reception-check .build/module-cache
xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
  Shared/APRSPacket.swift Shared/APRSMessaging.swift Shared/APRSReception.swift \
  Tests/APRSReceptionCheck/main.swift -o .build/reception-check/check
.build/reception-check/check
