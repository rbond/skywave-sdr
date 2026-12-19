#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
derived="${SKYWAVE_DERIVED_DATA:-.build/Studio/derived}"
objects="$derived/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList"
[[ -f "$objects" ]] || { print -u2 "Build the arm64 SkywaveSDR Mac Debug target in $derived first."; exit 1; }
base=Tests/StudioWave6Check
out="${SKYWAVE_TOOL_CHECK_OUTPUT:-.build/Studio/tests/studio-wave6}"
out="${out:a}"
mkdir -p "$out/logs" "$out/module-cache"
scratch=$(mktemp -d "$out/fixture.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
bundle="$scratch/StudioPhone.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources" "$scratch/src"
cat > "$bundle/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>com.skywave.check.phone</string>
    <key>CFBundleExecutable</key><string>StudioPhone</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
</dict></plist>
PLIST
cp "$derived/Build/Products/Debug/SkywaveSDR.app/Contents/Resources/Assets.car" \
    Shared/SatelliteOfflineLand.geojson Shared/APRSSymbolNames.json Shared/APRSSymbols-CREDITS.txt "$bundle/Resources/"
python3 "$base/aprs/extract.py" "$scratch/src"
python3 "$base/satellites/extract.py" "$scratch/src"
python3 "$base/extract.py" "$scratch/src"
xcrun swiftc -parse-as-library -whole-module-optimization -module-cache-path "$out/module-cache" \
    -I "$derived/Build/Products/Debug" -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
    "$base"/*.swift "$scratch"/src/*.swift \
    -Xlinker -filelist -Xlinker "$objects" -Xlinker -e -Xlinker _studio_phone_main \
    -lsqlite3 -lz -o "$bundle/MacOS/StudioPhone"

groups=(radio setup media aprs satellites)
if [[ -n "${SKYWAVE_PHONE_CHECK:-}" ]]; then
    (( ${groups[(Ie)$SKYWAVE_PHONE_CHECK]} )) || { print -u2 "Unknown screen group"; exit 2; }
    groups=("$SKYWAVE_PHONE_CHECK")
fi
result=0
for groupname in "${groups[@]}"; do
    home="$scratch/$groupname"
    mkdir -p "$home/Library/Application Support" "$home/Library/Preferences" "$home/tmp"
    HOME="$home" CFFIXED_USER_HOME="$home" TMPDIR="$home/tmp/" SKYWAVE_TEST_LOG_DIRECTORY="$out/logs" \
        SKYWAVE_PHONE_CHECK="$groupname" sandbox-exec -p '(version 1) (allow default) (deny network-outbound (remote ip))' \
        "$bundle/MacOS/StudioPhone" "$out" | tee "$out/$groupname.log" || result=1
done
exit $result
