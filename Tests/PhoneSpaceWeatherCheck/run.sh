#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/phone-space-weather .build/module-cache
xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
  SkywaveSDR/NOAASpaceWeather.swift SkywaveRemote/PhoneSpaceWeatherStore.swift \
  Tests/PhoneSpaceWeatherCheck/main.swift -o .build/phone-space-weather/check
.build/phone-space-weather/check
