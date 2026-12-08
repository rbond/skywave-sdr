#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
task_derived_data=${SKYWAVE_DERIVED_DATA:-.build/APRSMapImprovements-Mac}
task_bundle=.build/offline-map-view/APRSOfflineMapViewCheck.app
mkdir -p "$task_bundle/Contents/MacOS" "$task_bundle/Contents/Resources" .build/module-cache
cat > "$task_bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>APRSOfflineMapViewCheck</string>
<key>CFBundleIdentifier</key><string>com.skywave.check.aprs-offline-map</string>
<key>CFBundleName</key><string>APRSOfflineMapViewCheck</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
cp "$task_derived_data/Build/Products/Debug/SkywaveSDR.app/Contents/Resources/Assets.car" \
 Shared/APRSSymbolNames.json Shared/APRSSymbols-CREDITS.txt "$task_bundle/Contents/Resources/"
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
 -I "$task_derived_data/Build/Products/Debug" \
 -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
 Tests/APRSOfflineMapViewCheck/main.swift -Xlinker -filelist \
 -Xlinker "$task_derived_data/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
 -Xlinker -e -Xlinker _aprs_offline_map_view_check_main -lsqlite3 -lz \
 -o "$task_bundle/Contents/MacOS/APRSOfflineMapViewCheck"
"$task_bundle/Contents/MacOS/APRSOfflineMapViewCheck"
