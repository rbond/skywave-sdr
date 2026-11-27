#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/planning-weather
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
    Shared/OrbitVendor*.swift Shared/SatellitePlannerData.swift Shared/PlanningWeatherData.swift \
    Shared/PlanningWeatherClient.swift Shared/PlanningWeatherStore.swift SkywaveSDR/NWSLocationWeather.swift \
    Tests/PlanningWeatherCheck/main.swift -o .build/planning-weather/check
.build/planning-weather/check
