#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
derived="${SKYWAVE_DERIVED_DATA:-.build/Studio/derived}"
objects="$derived/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList"
if [[ ! -f "$objects" ]]; then
    print -u2 "Build the arm64 SkywaveSDR Debug target in $derived first."
    exit 1
fi
out="${SKYWAVE_MAP_CHECK_OUTPUT:-.build/Studio/tests/studio-maps}"
out="${out:a}"
mkdir -p "$out/module-cache" "$out/logs"
scratch=$(mktemp -d "$out/home.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
bundle="$scratch/StudioMapCheck.app/Contents"
resources="$derived/Build/Products/Debug/SkywaveSDR.app/Contents/Resources"
mkdir -p "$scratch/Library/Application Support" "$scratch/Library/Preferences" "$scratch/tmp" \
    "$bundle/MacOS" "$bundle/Resources"
# APRS uses NSImage(named:) and the main bundle's symbol catalog. Package
# just the test executable with its own ID and copies of those resources.
cat > "$bundle/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>StudioMapCheck</string>
    <key>CFBundleIdentifier</key><string>com.skywave.check.studio-maps</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
</dict></plist>
PLIST
cp "$resources/Assets.car" "$resources/APRSSymbolNames.json" "$resources/APRSSymbols-CREDITS.txt" "$bundle/Resources/"
xcrun swiftc -parse-as-library -module-cache-path "$out/module-cache" \
    -I "$derived/Build/Products/Debug" \
    -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
    Tests/StudioMapCheck/main.swift \
    -Xlinker -filelist -Xlinker "$objects" \
    -Xlinker -e -Xlinker _studio_map_check_main \
    -lsqlite3 -lz -o "$bundle/MacOS/StudioMapCheck"
HOME="$scratch" CFFIXED_USER_HOME="$scratch" TMPDIR="$scratch/tmp/" SKYWAVE_TEST_LOG_DIRECTORY="$out/logs" \
    "$bundle/MacOS/StudioMapCheck" "$out" | tee "$out/maps.log"
