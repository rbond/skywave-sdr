#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/satellite-operating
cp Shared/SatelliteOfflineLand.geojson .build/satellite-operating/
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
    -I .build/Xcode/Build/Products/Debug \
    -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
    Tests/SatelliteOperatingCheck/live.swift \
    -Xlinker -filelist \
    -Xlinker .build/Xcode/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList \
    -Xlinker -e -Xlinker _satellite_live_tracking_check_main \
    -lsqlite3 -lz -o .build/satellite-operating/live-check
.build/satellite-operating/live-check
