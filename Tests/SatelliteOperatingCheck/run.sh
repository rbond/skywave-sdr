#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/satellite-operating
xcrun swiftc -parse-as-library -O -module-cache-path .build/module-cache \
    Shared/OrbitVendor*.swift Shared/SatellitePlannerData.swift Shared/SatellitePrediction.swift \
    Shared/SatelliteVisibility.swift Shared/SatellitePassRecommendations.swift \
    Tests/SatelliteOperatingCheck/main.swift -o .build/satellite-operating/check
.build/satellite-operating/check
