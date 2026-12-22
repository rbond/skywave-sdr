#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
out=.build/net-schedule
mkdir -p "$out/modules"
xcrun swiftc -swift-version 6 -module-cache-path "$out/modules" \
    SkywaveSDR/WeatherChannels.swift SkywaveSDR/NetSchedule.swift \
    Tests/NetScheduleCheck/main.swift -o "$out/check"
"$out/check"
