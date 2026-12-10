#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/remote-connection-backpressure .build/module-cache
transport_source=${SKYWAVE_REMOTE_CONNECTION_SOURCE:-Shared/RemoteConnection.swift}
xcrun swiftc -swift-version 6 -emit-module -emit-object -parse-as-library -module-name Network \
  -module-cache-path .build/module-cache Tests/RemoteConnectionBackpressureCheck/Network.swift \
  -emit-module-path .build/remote-connection-backpressure/Network.swiftmodule \
  -o .build/remote-connection-backpressure/Network.o
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path .build/module-cache \
  -I .build/remote-connection-backpressure "$transport_source" \
  Tests/RemoteConnectionBackpressureCheck/ProtocolStubs.swift Tests/RemoteConnectionBackpressureCheck/main.swift \
  .build/remote-connection-backpressure/Network.o -o .build/remote-connection-backpressure/check
.build/remote-connection-backpressure/check
