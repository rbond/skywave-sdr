#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
task_derived_data=${SKYWAVE_DERIVED_DATA:-.build/APRSOfflineMaps-Mac}
mkdir -p .build/aprs-offline-ui-check .build/module-cache
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
 -I "$task_derived_data/Build/Products/Debug" \
 -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
 Tests/APRSOfflineUIViewsCheck/main.swift -Xlinker -filelist \
 -Xlinker "$task_derived_data/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
 -Xlinker -e -Xlinker _aprs_offline_ui_views_check_main -lsqlite3 -lz \
 -o .build/aprs-offline-ui-check/view-check
.build/aprs-offline-ui-check/view-check
