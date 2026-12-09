#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p .build/aprs-is-authentication .build/module-cache
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path .build/module-cache \
 Shared/APRSPacket.swift Shared/APRSReception.swift Shared/APRSMessaging.swift \
 Shared/APRSISConfiguration.swift Shared/APRSISSettings.swift Shared/APRSISLineFramer.swift \
 Shared/APRSISOutboundPacket.swift Shared/APRSISTransport.swift Shared/APRSISSession.swift Tests/APRSISAuthenticationCheck/main.swift \
 -o .build/aprs-is-authentication/check
.build/aprs-is-authentication/check
