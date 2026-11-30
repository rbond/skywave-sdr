#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
task_derived_data=${SKYWAVE_DERIVED_DATA:-.build/DerivedData}
mkdir -p .build/kenwood-bluetooth-gps-check
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
  -I "$task_derived_data/Build/Products/Debug" \
  -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
  Tests/KenwoodBluetoothGPSCheck/main.swift \
  -Xlinker -filelist \
  -Xlinker "$task_derived_data/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
  -Xlinker -e -Xlinker _kenwood_bluetooth_gps_check_main -lsqlite3 -lz -o .build/kenwood-bluetooth-gps-check/check
.build/kenwood-bluetooth-gps-check/check
