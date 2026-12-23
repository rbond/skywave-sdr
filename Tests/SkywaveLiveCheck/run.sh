#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
out="$PWD/.build/skywave-live"
mkdir -p "$out"
(cd "${SKYWAVE_LIVE_ROOT:-../skywave_live}" && bash deployment/go.sh build -o "$out/test-relay" ./server)
xcrun swiftc -parse-as-library -swift-version 5 -strict-concurrency=complete -module-cache-path .build/module-cache \
    Shared/RemoteSpectrum.swift SkywaveSDR/LivePublisher{Protocol,Credential,Link}.swift \
    Tests/SkywaveLiveCheck/main.swift -o "$out/sender"
node Tests/SkywaveLiveCheck/check.mjs
