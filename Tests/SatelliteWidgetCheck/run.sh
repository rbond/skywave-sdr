#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/satellite-widget
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
    Shared/OrbitVendor*.swift Shared/SatellitePlannerData.swift Shared/SatellitePrediction.swift \
    Shared/SatelliteVisibility.swift Shared/SatellitePlannerStore.swift Shared/SatelliteTimeZone.swift \
    Shared/PlanningWeatherData.swift Shared/PlanningWeatherClient.swift Shared/PlanningWeatherStore.swift \
    LiveActivityShared/SatellitePassWidgetData.swift SkywaveRemote/SatelliteWidgetPublisher.swift \
    Tests/SatelliteWidgetCheck/main.swift -o .build/satellite-widget/check
.build/satellite-widget/check
