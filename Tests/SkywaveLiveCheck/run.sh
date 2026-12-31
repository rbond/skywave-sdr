#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
out="$PWD/.build/skywave-live"
mkdir -p "$out"
xcrun swiftc -D LIVE_PUBLISHER_CHECK -parse-as-library -swift-version 5 -strict-concurrency=complete -module-cache-path .build/module-cache \
    Shared/RemoteSpectrum.swift SkywaveSDR/Live{DialBuffer,StereoEncoder}.swift SkywaveSDR/LivePublisher{Audio,Protocol,Credential,Link}.swift \
    Tests/SkywaveLiveCheck/{main,GainCheck}.swift -o "$out/sender"
if [[ "${1:-}" == "--impulses" || "${1:-}" == "--audio" ]]; then
    "$out/sender" "$1"
    exit
fi
(cd "${SKYWAVE_LIVE_ROOT:-../skywave_live}" && bash deployment/go.sh build -o "$out/test-relay" ./server)
node Tests/SkywaveLiveCheck/check.mjs
