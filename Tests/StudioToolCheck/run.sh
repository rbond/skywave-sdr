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
out="${SKYWAVE_TOOL_CHECK_OUTPUT:-.build/Studio/tests/studio-tools}"
out="${out:a}"
mkdir -p "$out/module-cache" "$out/logs"
scratch=$(mktemp -d "$out/fixture.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
bundle="$scratch/StudioToolCheck.app/Contents"
resources="$derived/Build/Products/Debug/SkywaveSDR.app/Contents/Resources"
mkdir -p "$bundle/MacOS" "$bundle/Resources"
# Use the real compiled classifier and bundled chart with an isolated test identity.
cat > "$bundle/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>StudioToolCheck</string>
    <key>CFBundleIdentifier</key><string>com.skywave.check.studio-tools</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
</dict></plist>
PLIST
cp -R "$resources/Assets.car" "$resources/SkywaveModulation.mlmodelc" "$resources/SkywaveModulationReport.json" \
    "$resources/SatelliteOfflineLand.geojson" "$resources/NTIA-US-Frequency-Allocations.pdf" "$resources"/Help*.md "$resources/ClassifierExamples.json" \
    "$bundle/Resources/"
xcrun swiftc -parse-as-library -module-cache-path "$out/module-cache" \
    -I "$derived/Build/Products/Debug" \
    -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
    Tests/StudioToolCheck/*.swift \
    -Xlinker -filelist -Xlinker "$objects" \
    -Xlinker -e -Xlinker _studio_tool_check_main \
    -lsqlite3 -lz -o "$bundle/MacOS/StudioToolCheck"
SKYWAVE_TEST_LOG_DIRECTORY="$out/logs" \
    "$bundle/MacOS/StudioToolCheck" "$out" "$scratch" | tee "$out/tools.log"
