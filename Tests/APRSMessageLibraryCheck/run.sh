#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/message-library-check .build/module-cache
xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
  Shared/APRSPacket.swift Shared/APRSMessaging.swift Shared/APRSMessageLibrary.swift \
  Tests/APRSMessageLibraryCheck/main.swift -o .build/message-library-check/check
.build/message-library-check/check
