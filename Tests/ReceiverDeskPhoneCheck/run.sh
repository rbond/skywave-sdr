#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
derived="${SKYWAVE_DERIVED_DATA:-.build/Studio/derived}"
out="${SKYWAVE_DESK_PHONE_OUTPUT:-$PWD/.build/Studio/tests/receiver-desk-phone}"
out="${out:a}"
mkdir -p "$out/module-cache"
xcrun swiftc -parse-as-library -module-cache-path "$out/module-cache" \
    -I "$derived/Build/Products/Debug" \
    -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
    Tests/ReceiverDeskPhoneCheck/main.swift \
    -Xlinker -filelist \
    -Xlinker "$derived/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
    -Xlinker -e -Xlinker _receiver_desk_phone_check_main \
    -lsqlite3 -lz -o "$out/check"
scratch=$(mktemp -d "$out/home.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/Library/Application Support" "$scratch/Library/Preferences" "$scratch/tmp"
cd "$out"
HOME="$scratch" CFFIXED_USER_HOME="$scratch" TMPDIR="$scratch/tmp/" SKYWAVE_TEST_LOG_DIRECTORY="$out/logs" \
    "$out/check" "$@"
