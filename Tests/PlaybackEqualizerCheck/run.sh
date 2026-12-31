#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/playback-equalizer .build/module-cache
xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macos14.0" -O -parse-as-library -module-cache-path .build/module-cache \
    Shared/PlaybackEqualizer.swift SkywaveSDR/AudioBuffer.swift SkywaveSDR/RadioAudio.swift \
    Tests/PlaybackEqualizerCheck/main.swift -o .build/playback-equalizer/check
.build/playback-equalizer/check "$@"
