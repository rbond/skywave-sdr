#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
build="${SKYWAVE_DERIVED_DATA:-.build/SignalID-Mac}"
objects="$build/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList"
mkdir -p .build/BluetoothReaderCheck
xcrun swiftc -parse-as-library -Xfrontend -disable-sandbox -module-cache-path .build/module-cache \
  -I "$build/Build/Products/Debug" -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
  Tests/BluetoothReaderCheck/UI.swift -Xlinker -filelist -Xlinker "$objects" \
  -Xlinker -e -Xlinker _bluetooth_reader_ui -lsqlite3 -lz -o .build/BluetoothReaderCheck/ui
.build/BluetoothReaderCheck/ui
