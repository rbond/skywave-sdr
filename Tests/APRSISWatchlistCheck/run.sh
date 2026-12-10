#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/aprs-is-watchlist-check .build/module-cache
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macos14.0 -module-cache-path .build/module-cache \
  Shared/APRSPosition.swift Shared/APRSBeaconNavigation.swift Shared/APRSPacket.swift Shared/APRSMessaging.swift Shared/APRSSentBeaconHistory.swift Shared/BBLinkProtocol.swift Shared/PacketRadioSetup.swift \
  Shared/BBLinkBluetoothTransport.swift Shared/APRSDirectFeatures.swift Shared/APRSWatchlist.swift Shared/APRSRadioConversations.swift Shared/APRSPacketInput.swift Shared/APRSMessageInbox.swift Shared/APRSConnectionHealth.swift \
  Shared/RadioDiagnostics.swift Shared/PhysicalRadio.swift Shared/RadioRegistry.swift Shared/APRSSetupSummary.swift Shared/BBLinkAPRSSession.swift Shared/BBLinkRadioControl.swift Shared/BBLinkPacketSetupModel.swift \
  Shared/APRSISConfiguration.swift Shared/APRSISWatchlist.swift Shared/APRSISWatchlistView.swift \
  Tests/Support/BBLinkRadio.swift Tests/APRSISWatchlistCheck/main.swift -o .build/aprs-is-watchlist-check/check
.build/aprs-is-watchlist-check/check
