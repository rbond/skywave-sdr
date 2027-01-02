#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/sstv-check .build/module-cache
xcrun swiftc -O -swift-version 6 -module-cache-path .build/module-cache \
  Shared/SSTVDecoder.swift Tests/SSTVCheck/main.swift -o .build/sstv-check/check
.build/sstv-check/check
