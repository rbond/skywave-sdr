#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
derived="${SKYWAVE_DERIVED_DATA:-.build/Xcode}"
out="${SKYWAVE_CHECK_OUTPUT:-.build/kenwood-spectrum-check}"
mkdir -p "$out/module-cache"
out="${out:A}"
for support in KenwoodRadio KenwoodDeskAudio; do
  { echo '@testable import SkywaveSDR'; cat "Tests/Support/$support.swift"; } > "$out/$support.swift"
done
xcrun swiftc -parse-as-library -module-cache-path "$out/module-cache" \
  -I "$derived/Build/Products/Debug" \
  -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
  "$out/KenwoodRadio.swift" "$out/KenwoodDeskAudio.swift" \
  Tests/Support/BBLinkRadio.swift Tests/KenwoodSpectrumCheck/main.swift \
  -Xlinker -filelist \
  -Xlinker "$derived/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
  -Xlinker -e -Xlinker _kenwood_spectrum_check_main \
  -lsqlite3 -lz -o "$out/check"
# Keep simulated endpoint registration and Discovery data out of the live app.
scratch=$(mktemp -d "$out/home.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/Library/Application Support" "$scratch/Library/Preferences" "$scratch/tmp"
HOME="$scratch" CFFIXED_USER_HOME="$scratch" TMPDIR="$scratch/tmp/" SKYWAVE_TEST_LOG_DIRECTORY="$scratch/logs" \
  "$out/check" "$out"
