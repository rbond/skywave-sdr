#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
mkdir -p .build/aprs-background .build/module-cache
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
  LiveActivityShared/APRSActivityState.swift LiveActivityShared/APRSActivityViews.swift \
  Tests/APRSActivityCheck/main.swift -o .build/aprs-background/activity-check
.build/aprs-background/activity-check
