#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/../.."
out=.build/BluetoothReaderCheck
mkdir -p "$out"
swiftc -swift-version 6 -module-cache-path "$out/ModuleCache" \
    Shared/PhysicalRadio.swift Shared/RadioRegistry.swift Shared/BluetoothValueDecoder.swift \
    SkywaveSDR/BluetoothMonitor.swift SkywaveSDR/BluetoothGATTConnection.swift SkywaveSDR/BluetoothReader.swift \
    Tests/BluetoothReaderCheck/ReaderCheck.swift -o "$out/check"
"$out/check"
