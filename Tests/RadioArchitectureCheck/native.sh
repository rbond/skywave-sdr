#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/radio-architecture
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
 -I .build/Xcode/Build/Products/Debug -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
 Tests/RadioArchitectureCheck/native.swift \
 -Xlinker -filelist -Xlinker .build/Xcode/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList \
 -Xlinker -e -Xlinker _radio_architecture_native_main -lsqlite3 -lz -o .build/radio-architecture/native-check
.build/radio-architecture/native-check
