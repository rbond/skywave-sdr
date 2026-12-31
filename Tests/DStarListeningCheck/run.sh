#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
derived="${SKYWAVE_DERIVED_DATA:-.build/Xcode}"
mkdir -p .build/dstar-listening
{ print '@testable import SkywaveSDR'; cat Tests/Support/KenwoodRadio.swift; } > .build/dstar-listening/TestKenwoodRadio.swift
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
  -I "$derived/Build/Products/Debug" \
  -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
  Tests/DStarListeningCheck/main.swift .build/dstar-listening/TestKenwoodRadio.swift \
  -Xlinker -filelist \
  -Xlinker "$derived/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
  -Xlinker -e -Xlinker _dstar_listening_check_main \
  -lsqlite3 -lz -o .build/dstar-listening/check
SKYWAVE_TEST_LOG_DIRECTORY="$PWD/.build/dstar-listening/logs" .build/dstar-listening/check "$@"
