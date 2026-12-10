#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
mkdir -p .build/bblink .build/module-cache
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
  Shared/APRSPosition.swift Shared/APRSBeaconNavigation.swift Shared/APRSPacket.swift Shared/APRSMessaging.swift Shared/APRSSentBeaconHistory.swift Shared/BBLinkProtocol.swift Shared/PacketRadioSetup.swift \
  LiveActivityShared/APRSActivityState.swift SkywaveRemote/BBLinkAPRSLiveActivitySnapshot.swift \
  Shared/BBLinkBluetoothTransport.swift Shared/APRSDirectFeatures.swift Shared/APRSWatchlist.swift Shared/APRSRadioConversations.swift Shared/APRSPacketInput.swift Shared/APRSMessageInbox.swift Shared/APRSConnectionHealth.swift Shared/RadioDiagnostics.swift Shared/PhysicalRadio.swift Shared/RadioRegistry.swift Shared/APRSSetupSummary.swift Shared/BBLinkAPRSSession.swift \
  Shared/BBLinkRadioControl.swift Shared/BBLinkPacketSetupModel.swift \
  Tests/Support/BBLinkRadio.swift Tests/BBLinkPacketSetupCheck/main.swift -o .build/bblink/packet-setup-check
.build/bblink/packet-setup-check
