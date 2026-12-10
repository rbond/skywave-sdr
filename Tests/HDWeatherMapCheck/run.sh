#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
task_derived_data=${SKYWAVE_DERIVED_DATA:-.build/Xcode}
mkdir -p .build/hd-weather-map-check .build/module-cache
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
 -I "$task_derived_data/Build/Products/Debug" \
 -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
 Tests/HDWeatherMapCheck/main.swift -Xlinker -filelist \
 -Xlinker "$task_derived_data/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
 -Xlinker -e -Xlinker _hd_weather_map_check_main -lsqlite3 -lz \
 -o .build/hd-weather-map-check/check
# Keep the native fixture independent of network state, including the detached
# map's online/offline mode-transition check. Local WindowServer IPC is allowed.
sandbox-exec -p '(version 1) (allow default) (deny network-outbound (remote ip))' \
 .build/hd-weather-map-check/check
