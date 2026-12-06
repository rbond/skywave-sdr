#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
song_build="${SKYWAVE_SONG_BUILD:-.build/song-identification-mac}"
song_objects="$song_build/Build/Intermediates.noindex/SkywaveSDR.build/Debug/SkywaveSDR.build/Objects-normal/arm64/SkywaveSDR.LinkFileList"
if [[ ! -f "$song_objects" ]]; then
  print -u2 "Build the Debug SkywaveSDR target into $song_build first, or set SKYWAVE_SONG_BUILD."
  exit 1
fi
mkdir -p .build/remote-song-routing .build/module-cache
xcrun swiftc -parse-as-library -Xfrontend -disable-sandbox -module-cache-path .build/module-cache \
  -I "$song_build/Build/Products/Debug" \
  -import-objc-header SkywaveSDR/SkywaveSDR-Bridging-Header.h \
  Tests/RemoteSongRoutingCheck/native.swift \
  -Xlinker -filelist -Xlinker "$song_objects" \
  -Xlinker -e -Xlinker _remote_song_routing_native_main \
  -lsqlite3 -lz -o .build/remote-song-routing/check
SKYWAVE_TEST_LOG_DIRECTORY="$PWD/.build/remote-song-routing/logs" .build/remote-song-routing/check
