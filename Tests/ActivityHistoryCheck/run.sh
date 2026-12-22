#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
out=.build/activity-history/check
mkdir -p "$out/module-cache"
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path "$out/module-cache" \
    SkywaveSDR/WeatherChannels.swift SkywaveSDR/ChannelActivityLog.swift SkywaveSDR/ActivityCalendarPeriod.swift \
    Tests/ActivityHistoryCheck/main.swift -o "$out/test"
"$out/test"
