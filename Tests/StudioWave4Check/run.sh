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
out="${SKYWAVE_TOOL_CHECK_OUTPUT:-.build/Studio/tests/studio-wave4}"
out="${out:a}"
mkdir -p "$out/module-cache" "$out/logs"
scratch=$(mktemp -d "$out/fixture.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
bundle="$scratch/StudioWave4Check.app/Contents"
resources="$derived/Build/Products/Debug/SkywaveSDR.app/Contents/Resources"
mkdir -p "$bundle/MacOS" "$bundle/Resources"
# Keep the test identity separate from the installed app. Only use offline resources.
cat > "$bundle/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>StudioWave4Check</string>
    <key>CFBundleIdentifier</key><string>com.skywave.check.studio-wave4</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
</dict></plist>
PLIST
cp "$resources/Assets.car" "$resources/APRSSymbolNames.json" "$resources/APRSSymbols-CREDITS.txt" \
    "$resources"/Kenwood-TH-D74A-E-*.pdf "$resources"/Help*.md "$bundle/Resources/"
xcrun swiftc -parse-as-library -module-cache-path "$out/module-cache" \
    -I "$derived/Build/Products/Debug" \
    -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
    Tests/Support/KenwoodRadio.swift Tests/Support/BBLinkRadio.swift \
    Tests/StudioWave3Check/Configuration.swift Tests/StudioToolCheck/WindowCheck.swift Tests/StudioWave4Check/*.swift \
    -Xlinker -filelist -Xlinker "$objects" \
    -Xlinker -e -Xlinker _studio_wave4_check_main \
    -lsqlite3 -lz -o "$bundle/MacOS/StudioWave4Check"
SKYWAVE_TEST_LOG_DIRECTORY="$out/logs" \
    sandbox-exec -p '(version 1) (allow default) (deny network-outbound (remote ip))' \
    "$bundle/MacOS/StudioWave4Check" "$out" "$scratch" | tee "$out/wave4.log"
