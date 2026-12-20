#!/bin/zsh
set -eu
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
out=.build/tv/displays
mkdir -p "$out"
cp Shared/SatelliteOfflineLand.geojson "$out/"

# Compile the production plots and choice panels on the host. Exclude the
# tvOS-only remote client and default focus policy from offscreen rendering.
{
    sed -n '/^extension Color {/,/^struct TVBrand:/p' SkywaveTV/SkywaveTVApp.swift | sed '$d'
    sed -e '/^struct TVListeningPicker:/,$d' -e '/\.prefersDefaultFocus/d' -e '/\.focusScope(choices)/d' \
        -e '/let preferred = options/d' SkywaveTV/TVChoices.swift
    sed '/^struct TVSpectrumView: /,/^}/d' SkywaveTV/TVSpectrumView.swift
    sed '/^struct TVAircraftView: /,/^}/d' SkywaveTV/TVAircraftView.swift
    sed -n '/^private struct TVOrbitDashboard: /,$p' SkywaveTV/TVSatelliteView.swift |
        sed 's/^private struct TVOrbitDashboard:/struct TVOrbitDashboard:/'
} > "$out/Displays.swift"

xcrun --sdk macosx swiftc -swift-version 5 -module-cache-path "$out/cache" -parse-as-library -whole-module-optimization \
    Shared/Flight{Watch,AlertMarker}.swift Shared/Remote{Aircraft,Protocol,Digital,APRS,Spectrum,SongIdentification}.swift \
    Shared/{OrbitVendor*,SatellitePlannerStore,SatellitePlannerData,SatellitePrediction,SatelliteVisibility}.swift \
    Shared/{SongIdentification,ReceiverSignalSettings,APRSPacket,APRSReception,APRSConnectionHealth,APRSSetupSummary}.swift \
    Shared/{APRSMessaging,APRSMessageInbox,APRSMessageLibrary,APRSRadioConversations,APRSPacketInput,APRSPosition,APRSMapCamera}.swift \
    SkywaveTV/TV{SatelliteForecast,SatelliteMap,GlobeSurface}.swift \
    "$out/Displays.swift" Tests/TVDisplaysCheck/main.swift -o "$out/check"
"$out/check"
