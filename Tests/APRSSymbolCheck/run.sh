#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
task_output=.build/aprs-symbol-check
task_bundle="$task_output/APRSSymbolCheck.app"
mkdir -p "$task_bundle/Contents/MacOS" "$task_bundle/Contents/Resources" .build/aprs-symbols-module-cache
cat > "$task_bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>APRSSymbolCheck</string>
<key>CFBundleIdentifier</key><string>com.skywave.check.aprs-symbols</string>
<key>CFBundleName</key><string>APRSSymbolCheck</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
xcrun actool Shared/APRSSymbolAssets.xcassets --compile "$task_bundle/Contents/Resources" \
  --platform macosx --minimum-deployment-target 14.0 --target-device mac --output-format human-readable-text
cp Shared/APRSSymbolNames.json Shared/APRSSymbols-CREDITS.txt "$task_bundle/Contents/Resources/"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macos14.0 \
  -module-cache-path .build/aprs-symbols-module-cache \
  Shared/APRSPacket.swift Shared/APRSMapFilter.swift Shared/APRSMapFilterControls.swift \
  Shared/APRSMapCamera.swift Shared/APRSMapNavigation.swift \
  Shared/APRSSymbol.swift Shared/APRSStationMapIcon.swift Shared/APRSSymbolReferenceView.swift \
  Tests/APRSSymbolCheck/main.swift -o "$task_bundle/Contents/MacOS/APRSSymbolCheck"
"$task_bundle/Contents/MacOS/APRSSymbolCheck"
