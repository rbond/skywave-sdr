#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/phone-aprs-is .build/module-cache
xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path .build/module-cache \
  Shared/APRSPosition.swift Shared/APRSBeaconNavigation.swift Shared/APRSPacket.swift Shared/APRSMessaging.swift Shared/APRSSentBeaconHistory.swift Shared/APRSReception.swift Shared/BBLinkProtocol.swift Shared/PacketRadioSetup.swift \
  Shared/BBLinkBluetoothTransport.swift Shared/APRSDirectFeatures.swift Shared/APRSLocalToolsStore.swift Shared/APRSWatchlist.swift Shared/APRSRadioConversations.swift Shared/APRSPacketInput.swift Shared/APRSMessageInbox.swift Shared/APRSConnectionHealth.swift \
  Shared/RadioDiagnostics.swift Shared/PhysicalRadio.swift Shared/RadioRegistry.swift Shared/APRSSetupSummary.swift Shared/BBLinkAPRSSession.swift Shared/BBLinkRadioControl.swift Shared/BBLinkPacketSetupModel.swift \
  Shared/APRSISWatchlist.swift Shared/APRSISConfiguration.swift Shared/APRSISSettings.swift Shared/APRSISCredentialStore.swift Shared/APRSISAutomaticBeaconing.swift Shared/APRSISBeaconHistory.swift Shared/APRSISConversations.swift Shared/APRSDevicePosition.swift \
 Shared/APRSISTransmitController.swift Shared/APRSISFeedPresets.swift Shared/APRSISLineFramer.swift Shared/APRSISOutboundPacket.swift Shared/APRSISTransport.swift Shared/APRSISSession.swift \
  SkywaveRemote/PhoneAPRSISService.swift Tests/Support/BBLinkRadio.swift Tests/PhoneAPRSISCheck/main.swift -o .build/phone-aprs-is/check
.build/phone-aprs-is/check
