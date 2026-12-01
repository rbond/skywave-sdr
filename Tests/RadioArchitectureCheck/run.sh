#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/radio-architecture .build/module-cache
xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
 Shared/PhysicalRadio.swift Shared/RadioRegistry.swift Tests/RadioArchitectureCheck/main.swift \
 -o .build/radio-architecture/check
.build/radio-architecture/check
