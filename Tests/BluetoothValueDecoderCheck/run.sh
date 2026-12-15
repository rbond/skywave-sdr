#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/../.."
out=.build/BluetoothValueDecoderCheck
mkdir -p "$out"
swiftc -swift-version 6 -module-cache-path "$out/ModuleCache" \
    Shared/BluetoothValueDecoder.swift Tests/BluetoothValueDecoderCheck/main.swift -o "$out/check"
"$out/check"
