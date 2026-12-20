#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
derived="${SKYWAVE_DERIVED_DATA:-.build/tv-aircraft/Mac}"
out="$PWD/.build/tv-aircraft/check"
mkdir -p "$out/module-cache"
xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path "$out/module-cache" \
    -I "$derived/Build/Products/Debug" \
    -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
    Tests/TVAircraftCheck/main.swift \
    -Xlinker -filelist \
    -Xlinker "$derived/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
    -Xlinker -e -Xlinker _tv_aircraft_check_main -lsqlite3 -lz -o "$out/check"

# Keep app-wide stores, logs and preferences separate from the installed app.
scratch=$(mktemp -d "$out/home.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/Library/Application Support" "$scratch/Library/Preferences" "$scratch/tmp"
HOME="$scratch" CFFIXED_USER_HOME="$scratch" TMPDIR="$scratch/tmp/" SKYWAVE_TEST_LOG_DIRECTORY="$out/logs" \
    DYLD_LIBRARY_PATH="$derived/Build/Products/Debug/SkywaveSDR.app/Contents/Frameworks" "$out/check"
