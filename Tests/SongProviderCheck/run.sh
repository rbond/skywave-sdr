#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/song-providers .build/module-cache
xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
 Shared/SongIdentification.swift SkywaveSDR/SongCredentialStore.swift \
 SkywaveSDR/OpenAISongDetailsClient.swift SkywaveSDR/ShazamSongRecognizer.swift \
 Tests/SongProviderCheck/main.swift -o .build/song-providers/check
.build/song-providers/check
