#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
derived="${SKYWAVE_DERIVED_DATA:-.build/skywave-live/Derived}"
out="$PWD/.build/skywave-live/phase11"
mkdir -p "$out"
(
    cd "${SKYWAVE_LIVE_ROOT:-../skywave_live}"
    source deployment/env.sh
    mkdir -p .build/phase11
    bash deployment/go.sh build -o .build/phase11/native-relay ./server
)
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
    -I "$derived/Build/Products/Debug" -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
    Tests/LiveModulesCheck/main.swift -Xlinker -filelist \
    -Xlinker "$derived/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
    -Xlinker -e -Xlinker _live_modules_check_main -lsqlite3 -lz -o "$out/check"
node Tests/LiveModulesCheck/check.mjs
