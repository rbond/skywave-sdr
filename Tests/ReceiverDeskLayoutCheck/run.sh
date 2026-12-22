#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mode=layout
derived=.build/Studio/derived
flags=()
if [[ "${1:-}" == --baseline ]]; then
    mode=baseline
    derived=.build/Studio/baseline
    flags=(-D LAYOUT_BASELINE)
    shift
fi
if (( $# )); then
    print -u2 'Usage: zsh Tests/ReceiverDeskLayoutCheck/run.sh [--baseline]'
    exit 2
fi
derived="${SKYWAVE_DERIVED_DATA:-$derived}"
objects="$derived/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList"
if [[ ! -f "$objects" ]]; then
    print -u2 "Build SkywaveSDR Debug for arm64 into $derived first."
    exit 1
fi
out="${SKYWAVE_DESK_CHECK_OUTPUT:-.build/Studio/tests/receiver-desk}"
out="${out:a}"
mkdir -p "$out/module-cache" "$out/$mode-logs"
xcrun swiftc -parse-as-library "${flags[@]}" -module-cache-path "$out/module-cache" \
    -I "$derived/Build/Products/Debug" \
    -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
    Tests/ReceiverDeskLayoutCheck/main.swift \
    -Xlinker -filelist -Xlinker "$objects" \
    -Xlinker -e -Xlinker _receiver_desk_layout_check_main \
    -lsqlite3 -lz -o "$out/$mode-check"

# The app also has process-wide stores that use Application Support and standard defaults.
scratch=$(mktemp -d "$out/$mode-home.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/Library/Application Support" "$scratch/Library/Preferences" "$scratch/tmp"
# Render the antenna icon from the same asset catalog as the application.
bundle="$scratch/DeskLayout.app/Contents"
mkdir -p "$bundle/Resources" "$bundle/MacOS"
cp "$derived/Build/Products/Debug/SkywaveSDR.app/Contents/Resources/Assets.car" "$bundle/Resources/"
cp "$out/$mode-check" "$bundle/MacOS/DeskLayout"
cat > "$bundle/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>DeskLayout</string>
    <key>CFBundleIdentifier</key><string>com.skywave.check.desk-layout</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
</dict></plist>
PLIST
HOME="$scratch" CFFIXED_USER_HOME="$scratch" TMPDIR="$scratch/tmp/" SKYWAVE_TEST_LOG_DIRECTORY="$out/$mode-logs" \
    "$bundle/MacOS/DeskLayout" "$out" | tee "$out/$mode.log"
print "Desk screenshots and logs saved in $out"
