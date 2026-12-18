#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
if [[ "${1:-}" == --layout ]]; then
    task_derived_data=${SKYWAVE_DERIVED_DATA:-.build/Studio/derived}
    out="${SKYWAVE_RADTEL_OUTPUT:-$PWD/.build/Studio/tests/radtel}"
else
    task_derived_data=${SKYWAVE_DERIVED_DATA:-.build/Xcode}
    out="${SKYWAVE_RADTEL_OUTPUT:-$PWD/.build/radtel-audio}"
fi
out="${out:A}"
cache="$out/module-cache"
mkdir -p "$out" "$cache"
xcrun swiftc -parse-as-library -module-cache-path "$cache" \
 -I "$task_derived_data/Build/Products/Debug" -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
 Tests/RadtelAudioCheck/main.swift \
 -Xlinker -filelist -Xlinker "$task_derived_data/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
 -Xlinker -e -Xlinker _radtel_audio_check_main -lsqlite3 -lz -o "$out/check"
scratch=$(mktemp -d "$out/home.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/Library/Application Support" "$scratch/Library/Preferences" "$scratch/tmp"
HOME="$scratch" CFFIXED_USER_HOME="$scratch" TMPDIR="$scratch/tmp/" SKYWAVE_TEST_LOG_DIRECTORY="${SKYWAVE_TEST_LOG_DIRECTORY:-$out/logs}" \
    "$out/check" "$@"
