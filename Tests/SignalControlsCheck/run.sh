#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/signal-controls/check .build/module-cache
objects=()
for source in SkywaveSDR/SignalDSP/*.c; do
 object=".build/signal-controls/check/${source:t:r}.o"
 xcrun clang -O2 -I Vendor/speexdsp/include -c "$source" -o "$object"
 objects+=("$object")
done
xcrun swiftc -O -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
 -import-objc-header Vendor/speexdsp/include/speex/speex_preprocess.h \
 Shared/ReceiverSignalSettings.swift SkywaveSDR/ReceiverDeskSettings.swift \
 SkywaveSDR/WeatherChannels.swift SkywaveSDR/ListeningFilters.swift \
 Tests/SignalControlsCheck/main.swift "${objects[@]}" -o .build/signal-controls/check/run
.build/signal-controls/check/run

xcrun clang Tests/SignalControlsCheck/sdrplay.c -o .build/signal-controls/check/sdrplay
.build/signal-controls/check/sdrplay
