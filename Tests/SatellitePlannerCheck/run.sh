#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/satellite-planner
xcrun swiftc -parse-as-library -O -module-cache-path .build/module-cache \
    Shared/OrbitVendor*.swift Shared/SatellitePlannerData.swift Shared/SatellitePrediction.swift Shared/SatelliteVisibility.swift \
    Shared/SatellitePlannerStore.swift Shared/SatelliteTransfer.swift Shared/SatelliteTimeZone.swift Tests/SatellitePlannerCheck/main.swift \
    -o .build/satellite-planner/check
.build/satellite-planner/check
