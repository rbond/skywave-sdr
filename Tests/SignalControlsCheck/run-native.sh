#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
signal_build="${SKYWAVE_SIGNAL_BUILD:-.build/signal-controls/mac}"
mkdir -p .build/signal-controls/native .build/module-cache
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
 -I "$signal_build/Build/Products/Debug" \
 -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
 Tests/SignalControlsCheck/native.swift \
 -Xlinker -filelist -Xlinker "$signal_build/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList" \
 -Xlinker -e -Xlinker _signal_controls_native_main \
 -lsqlite3 -lz -o .build/signal-controls/native/check
# The native check is a command-line executable, so give HDDecoder the same
# bundled runtime that the tested Mac target loads from Contents/Frameworks.
DYLD_LIBRARY_PATH="$signal_build/Build/Products/Debug/SkywaveSDR.app/Contents/Frameworks" .build/signal-controls/native/check
