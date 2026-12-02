#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
task_derived_data=${SKYWAVE_DERIVED_DATA:-.build/Xcode}
mkdir -p .build/radtel-gnss
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
 -I "$task_derived_data/Build/Products/Debug" -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
 Tests/RadtelGPSCheck/main.swift \
 -Xlinker -filelist -Xlinker "$task_derived_data/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
 -Xlinker -e -Xlinker _radtel_gps_check_main -lsqlite3 -lz -o .build/radtel-gnss/check
.build/radtel-gnss/check
