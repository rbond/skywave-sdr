#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build/remote-song-service .build/module-cache
xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
  Shared/SongIdentification.swift Shared/RemoteSongIdentification.swift \
  SkywaveSDR/SongAudioBroker.swift SkywaveSDR/SongIdentificationStore.swift \
  SkywaveSDR/RemoteSongIdentificationService.swift \
  Tests/SongIdentificationCheck/support.swift Tests/RemoteSongServiceCheck/main.swift \
  -o .build/remote-song-service/check
.build/remote-song-service/check
