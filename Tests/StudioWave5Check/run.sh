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
out="${SKYWAVE_TOOL_CHECK_OUTPUT:-.build/Studio/tests/studio-wave5}"
out="${out:a}"
mkdir -p "$out/module-cache" "$out/logs"
scratch=$(mktemp -d "$out/fixture.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
bundle="$scratch/StudioWave5Check.app/Contents"
resources="$derived/Build/Products/Debug/SkywaveSDR.app/Contents/Resources"
mkdir -p "$bundle/MacOS" "$bundle/Resources"
# Keep the test identity separate from the installed app. Only use offline resources.
cat > "$bundle/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>StudioWave5Check</string>
    <key>CFBundleIdentifier</key><string>com.skywave.check.studio-wave5</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
</dict></plist>
PLIST
cp "$resources/Assets.car" "$resources/APRSSymbolNames.json" "$resources/APRSSymbols-CREDITS.txt" \
    "$resources/HFAviationChannels.json" "$resources/ClassifierExamples.json" "$resources"/Help*.md "$bundle/Resources/"
flags=()
if [[ "${1:-}" == --without-atsc ]]; then flags=(-D SKYWAVE_WITHOUT_ATSC); fi
xcrun swiftc -parse-as-library "${flags[@]}" -module-cache-path "$out/module-cache" \
    -I "$derived/Build/Products/Debug" \
    -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
    Tests/StudioToolCheck/WindowCheck.swift Tests/StudioWave5Check/*.swift \
    -Xlinker -filelist -Xlinker "$objects" \
    -Xlinker -e -Xlinker _studio_wave5_check_main \
    -lsqlite3 -lz -o "$bundle/MacOS/StudioWave5Check"
SKYWAVE_TEST_LOG_DIRECTORY="$out/logs" \
    sandbox-exec -p '(version 1) (allow default) (deny network-outbound (remote ip))' \
    "$bundle/MacOS/StudioWave5Check" "$out" "$scratch" | tee "$out/wave5.log"
