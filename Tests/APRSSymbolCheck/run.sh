#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
derived="${SKYWAVE_DERIVED_DATA:-.build/Studio/derived}"
objects="$derived/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList"
resources="$derived/Build/Products/Debug/SkywaveSDR.app/Contents/Resources"
if [[ ! -f "$objects" || ! -f "$resources/Assets.car" ]]; then
  print -u2 "Build the arm64 SkywaveSDR Debug target in $derived first."
  exit 1
fi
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
# Exercise the same symbol catalog, navigation and detail views as the app.
cp "$resources/Assets.car" "$resources/APRSSymbolNames.json" "$resources/APRSSymbols-CREDITS.txt" "$task_bundle/Contents/Resources/"
xcrun swiftc -parse-as-library -swift-version 6 \
  -module-cache-path .build/aprs-symbols-module-cache \
  -I "$derived/Build/Products/Debug" \
  -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
  Tests/APRSSymbolCheck/main.swift \
  -Xlinker -filelist -Xlinker "$objects" \
  -Xlinker -e -Xlinker _aprs_symbol_check_main \
  -lsqlite3 -lz -o "$task_bundle/Contents/MacOS/APRSSymbolCheck"
"$task_bundle/Contents/MacOS/APRSSymbolCheck"
