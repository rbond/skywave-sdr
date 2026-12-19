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
out="$PWD/.build/Studio/tests/digital-stress"
mkdir -p "$out/logs" .build/module-cache
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
    -I "$derived/Build/Products/Debug" \
    -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
    Tests/FTActivityStressCheck/main.swift \
    -Xlinker -filelist -Xlinker "$objects" \
    -Xlinker -e -Xlinker _ft_activity_stress_check_main \
    -lsqlite3 -lz -o "$out/check"
SKYWAVE_TEST_LOG_DIRECTORY="$out/logs" \
    sandbox-exec -p '(version 1) (allow default) (deny network-outbound (remote ip))' \
    "$out/check" "$@"
