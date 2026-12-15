#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/module-cache
xcrun swiftc -O -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
  SkywaveSDR/SignalIDAnalysis.swift SkywaveSDR/SignalIDCatalog.swift SkywaveSDR/SignalIDOffline.swift \
  Tests/SignalIDCheck/Offline.swift Tests/SignalIDCheck/main.swift \
  -o .build/signal-id-check
.build/signal-id-check "$@"
