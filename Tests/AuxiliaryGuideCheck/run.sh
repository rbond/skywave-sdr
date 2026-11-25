#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/auxfog-check
xcrun swiftc -parse-as-library -module-cache-path .build/module-cache \
    SkywaveSDR/AuxiliaryGuideStore.swift SkywaveSDR/AuxiliaryGuideReader.swift Tests/AuxiliaryGuideCheck/main.swift \
    -o .build/auxfog-check/check
.build/auxfog-check/check "$@"
