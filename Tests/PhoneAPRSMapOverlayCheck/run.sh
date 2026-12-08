#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
task_derived_data=${SKYWAVE_DERIVED_DATA:-.build/Xcode}
mkdir -p .build/phone-aprs-overlay .build/module-cache
xcrun swiftc -parse-as-library -Xfrontend -disable-access-control -module-cache-path .build/module-cache \
  -I "$task_derived_data/Build/Products/Debug" \
  -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
  Tests/PhoneAPRSMapOverlayCheck/ProductionTypes.swift \
  SkywaveRemote/PhoneAPRSISService.swift SkywaveRemote/PhoneAPRSISMapOverlay.swift \
  Tests/Support/BBLinkRadio.swift Tests/PhoneAPRSMapOverlayCheck/native.swift \
  -Xlinker -filelist \
  -Xlinker "$task_derived_data/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
  -Xlinker -e -Xlinker _phone_aprs_overlay_check_main -lsqlite3 -lz -o .build/phone-aprs-overlay/check
.build/phone-aprs-overlay/check
