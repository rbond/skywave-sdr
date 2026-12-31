#!/bin/zsh
set -eu
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
out=.build/tv/client
mkdir -p "$out"

# Host the actual tvOS client on macOS. Keep TLS, the wire protocol and all
# client state transitions intact. Substitute only the platform audio output,
# Keychain persistence and Bonjour resolution. Never access a real paired Mac.
sed '/^import AVFoundation/d;s/NWConnection(to: mac.endpoint,/NWConnection(to: LifecycleEndpoint.resolve(mac.endpoint),/' \
    SkywaveTV/TVClient.swift > "$out/TVClient.swift"
grep -q 'LifecycleEndpoint.resolve(mac.endpoint)' "$out/TVClient.swift"
sed '/^\/\/\/ ActivityKit/,$d' Tests/RemoteLifecycleCheck/PlatformStubs.swift > "$out/Stubs.swift"
sed '/^    private static func query/,$d' Shared/RemotePairing.swift > "$out/Pairing.swift"
cat >> "$out/Pairing.swift" <<'PAIRING'
    @MainActor static var storage = [String:String]()
    @MainActor static func load(account: String) throws -> String? { storage[account] }
    @MainActor static func save(_ key: String, account: String) throws { storage[account] = key }
    @MainActor static func forget(account: String) throws { storage[account] = nil }
}
PAIRING

xcrun swiftc -swift-version 5 -module-cache-path "$out/host-cache" -parse-as-library -whole-module-optimization \
    Shared/Remote{Aircraft,Protocol,Digital,Connection,APRS,Spectrum,SongIdentification}.swift \
    Shared/{OrbitVendor*,SatelliteTransfer,SatellitePlannerStore,SatellitePlannerData,SatellitePrediction,SatelliteVisibility}.swift \
    Shared/{SongIdentification,ReceiverSignalSettings,PlaybackEqualizer,APRSPacket,APRSReception,APRSConnectionHealth,APRSSetupSummary}.swift \
    Shared/{APRSMessaging,APRSMessageInbox,APRSMessageLibrary,APRSRadioConversations,APRSPacketInput,APRSPosition}.swift \
    "$out"/{Pairing,TVClient,Stubs}.swift Tests/TVClientCheck/main.swift -o "$out/check"
"$out/check"
