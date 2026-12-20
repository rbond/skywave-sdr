#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
out="$PWD/.build/flight-watch/tests"
mkdir -p "$out/tmp" "$out/module-cache"
export TMPDIR="$out/tmp/"
xcrun --sdk macosx swiftc -swift-version 6 -module-cache-path "$out/module-cache" \
    Shared/FlightWatch.swift Tests/FlightWatchCheck/main.swift -o "$out/check"
"$out/check"
