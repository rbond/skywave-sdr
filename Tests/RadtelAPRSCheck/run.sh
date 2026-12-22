#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
task_derived_data=${SKYWAVE_DERIVED_DATA:-.build/Xcode}
mkdir -p .build/radtel-aprs
# Exercise the phone's read-only trip projection against the same BLE fixture.
{ echo '@testable import SkywaveSDR'; cat SkywaveRemote/APRSTrip.swift SkywaveRemote/APRSTripSource.swift; } > .build/radtel-aprs/Trip.swift
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
 .build/radtel-aprs/Trip.swift Tests/RadtelAPRSCheck/TripChecks.swift Tests/Support/BBLinkRadio.swift \
 -I "$task_derived_data/Build/Products/Debug" -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
 Tests/RadtelAPRSCheck/main.swift Tests/RadtelAPRSCheck/BeaconChecks.swift Tests/RadtelAPRSCheck/MessageChecks.swift Tests/RadtelAPRSCheck/BluetoothChecks.swift Tests/RadtelAPRSCheck/PhoneChecks.swift Tests/RadtelAPRSCheck/RelayChecks.swift \
 -Xlinker -filelist -Xlinker "$task_derived_data/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
 -Xlinker -e -Xlinker _radtel_aprs_check_main -lsqlite3 -lz -o .build/radtel-aprs/check
.build/radtel-aprs/check
