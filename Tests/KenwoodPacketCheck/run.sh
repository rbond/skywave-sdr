#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
mkdir -p .build/module-cache
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
  Shared/*.swift \
  SkywaveSDR/APRSDecoder.swift SkywaveSDR/AISDecoder.swift \
  SkywaveSDR/APRSPacketInput.swift SkywaveSDR/APRSMessaging.swift \
  SkywaveSDR/APRSMessageInbox.swift SkywaveSDR/APRSBeaconTransmitter.swift \
  SkywaveSDR/SerialPacketPort.swift SkywaveSDR/APRSSerialInput.swift \
  SkywaveSDR/KenwoodControl.swift SkywaveSDR/KenwoodGPS.swift \
  SkywaveSDR/KenwoodRemoteAPRS.swift SkywaveSDR/RadioConfigurationStore.swift \
  SkywaveSDR/SkywaveLog.swift Tests/Support/KenwoodRadio.swift \
  Tests/KenwoodPacketCheck/main.swift -lsqlite3 -o .build/kenwood-packet-check
.build/kenwood-packet-check "$@"
