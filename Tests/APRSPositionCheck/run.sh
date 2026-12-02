#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/aprs-position-check .build/module-cache
xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
  Shared/APRSPacket.swift Shared/APRSPacketInput.swift Shared/APRSMessaging.swift \
  SkywaveSDR/AISDecoder.swift SkywaveSDR/APRSDecoder.swift \
  Tests/APRSPositionCheck/main.swift -o .build/aprs-position-check/check
.build/aprs-position-check/check
