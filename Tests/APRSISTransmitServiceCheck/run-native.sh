#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
task_derived_data=${SKYWAVE_DERIVED_DATA:-.build/APRSMapImprovements-Mac}
mkdir -p .build/aprs-is-transmit-service .build/module-cache
xcrun swiftc -parse-as-library -swift-version 6 -Xfrontend -disable-access-control -module-cache-path .build/module-cache \
 -I "$task_derived_data/Build/Products/Debug" \
 -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
 Tests/PhoneAPRSMapOverlayCheck/ProductionTypes.swift SkywaveRemote/PhoneAPRSISService.swift \
 Tests/APRSISTransmitServiceCheck/native.swift -Xlinker -filelist \
 -Xlinker "$task_derived_data/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
 -Xlinker -e -Xlinker _aprs_is_transmit_service_check_main -lsqlite3 -lz \
 -o .build/aprs-is-transmit-service/native-check
.build/aprs-is-transmit-service/native-check
