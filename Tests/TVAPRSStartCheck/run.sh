#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
derived="${SKYWAVE_DERIVED_DATA:-.build/tv2/Mac}"
mkdir -p .build/tv-aprs-start .build/module-cache
xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
  -I "$derived/Build/Products/Debug" \
  -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
  Tests/TVAPRSStartCheck/main.swift \
  -Xlinker -filelist \
  -Xlinker "$derived/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
  -Xlinker -e -Xlinker _tv_aprs_start_main -lsqlite3 -lz -o .build/tv-aprs-start/check
DYLD_LIBRARY_PATH="$derived/Build/Products/Debug/SkywaveSDR.app/Contents/Frameworks" .build/tv-aprs-start/check
