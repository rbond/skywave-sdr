#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
derived="${SKYWAVE_DERIVED_DATA:-.build/skywave-live/Derived}"
out="$PWD/.build/skywave-live/live-inputs"
mkdir -p "$out/module-cache"
xcrun swiftc -parse-as-library -module-cache-path "$out/module-cache" \
    -I "$derived/Build/Products/Debug" \
    -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
    Tests/LiveInputsCheck/main.swift Tests/LiveInputsCheck/Settings.swift \
    -Xlinker -filelist \
    -Xlinker "$derived/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
    -Xlinker -e -Xlinker _live_inputs_check_main \
    -lsqlite3 -lz -o "$out/check"
scratch=$(mktemp -d "$out/home.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/Library/Application Support" "$scratch/Library/Preferences" "$scratch/tmp"
cd "$out"
HOME="$scratch" CFFIXED_USER_HOME="$scratch" TMPDIR="$scratch/tmp/" SKYWAVE_TEST_LOG_DIRECTORY="$out/logs" \
    "$out/check"
