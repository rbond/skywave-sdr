#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build/song-identification .build/module-cache
xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
    Shared/SongIdentification.swift SkywaveSDR/SongAudioBroker.swift SkywaveSDR/SongIdentificationStore.swift \
    Tests/SongIdentificationCheck/support.swift Tests/SongIdentificationCheck/main.swift \
    -o .build/song-identification/check
.build/song-identification/check
