#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/satellite-reminders
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
    Shared/OrbitVendor*.swift Shared/SatellitePlannerData.swift Shared/SatellitePrediction.swift Shared/SatelliteVisibility.swift \
    Shared/SatellitePlannerStore.swift Shared/SatelliteTimeZone.swift Shared/SatellitePassAlerts.swift \
    Tests/SatellitePassAlertsCheck/main.swift -o .build/satellite-reminders/check
.build/satellite-reminders/check
