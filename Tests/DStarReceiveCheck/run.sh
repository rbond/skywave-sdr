#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/dstar-controls
{ print '@testable import SkywaveSDR'; cat Tests/Support/KenwoodRadio.swift; } > .build/dstar-controls/TestKenwoodRadio.swift
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
  -I .build/Xcode/Build/Products/Debug \
  -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
  Tests/DStarReceiveCheck/main.swift .build/dstar-controls/TestKenwoodRadio.swift \
  -Xlinker -filelist \
  -Xlinker .build/Xcode/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList \
  -Xlinker -e -Xlinker _dstar_receive_check_main \
  -lsqlite3 -lz -o .build/dstar-controls/check
SKYWAVE_TEST_LOG_DIRECTORY="$PWD/.build/dstar-controls/logs" .build/dstar-controls/check "$@"
