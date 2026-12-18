import SwiftUI

/// Navigation does not observe receiver samples, gain telemetry or live plot frames.
struct ReceiverSidebar: View, Equatable {
    var layout: ReceiverDeskLayout = .classic
    @Environment(\.openWindow) private var openWindow
    @State private var collapsedSidebarSections: Set<String> = []
    @State private var expandedStudioSections: Set<String> = ["WORKSPACE"]
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.layout == rhs.layout }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout == .studio ? 10 : 16) {
                if layout == .studio {
                    HStack(spacing: 7) {
                        Image(systemName: "waveform")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(StudioDeskColors.highlight)
                            .accessibilityHidden(true)
                        Text("Skywave").font(.system(size: 17, weight: .semibold))
                        Text("STUDIO").font(.system(size: 10, weight: .bold)).tracking(1)
                            .foregroundStyle(StudioDeskColors.highlight)
                    }
                    .accessibilityElement(children: .combine)
                    .padding(.vertical, 6)
                }
                sidebarSection("WORKSPACE") {
                    Label("Receiver Desk", systemImage: "waveform")
                        .font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(selectionColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(selectionColor)
                        .accessibilityAddTraits(.isSelected)
                        .padding(.bottom, 8)
                    shortcut("Receiver Setup", icon: "cable.connector", window: "receiver-setup")
                    shortcut("iPhone Remote", icon: "iphone", window: "iphone-remote")
                    shortcut("Local Listening Guide", icon: "map", window: "listening-guide")
                    shortcut("Signal Discovery", icon: "scope", window: "signal-discovery")
                    shortcut("Signal ID", icon: "waveform", window: "signal-id")
                    shortcut("Transmission Inbox", icon: "tray", window: "transmission-inbox")
                    shortcut("Activity Calendar", icon: "calendar", window: "activity-calendar")
                }

                sidebarSection("Scan") {
                    shortcut("Broadcast FM", icon: "magnifyingglass", window: "fm-scan")
                    shortcut("Broadcast AM", icon: "magnifyingglass", window: "am-scan")
                    shortcut("Scan My Pins", icon: "pin.circle", window: "scan-pins")
                    shortcut("Antenna A/B Test", icon: "antenna.radiowaves.left.and.right", window: "antenna-test")
                }

                sidebarSection("Weather") {
                    shortcut("NOAA Weather Radio", icon: "cloud.bolt.rain", window: "noaa-wx")
                    shortcut("Aviation WX", icon: "airplane", window: "aviation-wx")
                    shortcut("HD Weather/Traffic", icon: "cloud.rain", window: "hd-weather")
                    shortcut("GOES Satellite Weather", icon: "globe.americas.fill", window: "goes-weather")
                    shortcut("Backyard Sensors", icon: "thermometer.medium", window: "weather-sensors")
                    shortcut("Marine Warning Inbox", icon: "envelope", window: "navtex-inbox")
                    shortcut("Weather Balloon Tracker", icon: "balloon", window: "balloon-tracker")
                    shortcut("Cockpit Weather", icon: "cloud.rain", window: "uat-weather")
                    shortcut("Shortwave Weather Fax", icon: "photo.on.rectangle", window: "weather-fax")
                }

                sidebarSection("Positioning") {
                    shortcut("Sat Pass Planner", icon: "satellite", window: "satellite-planner")
                    shortcut("Live Aircraft Map", icon: "airplane", window: "aircraft-map")
                    shortcut("ACARS Inbox", icon: "envelope", window: "acars-inbox")
                    shortcut("Live Ship Map", icon: "sailboat", window: "ais-map")
                    shortcut("Local APRS Map", icon: "antenna.radiowaves.left.and.right", window: "aprs-map")
                    shortcut("APRS-IS Map", icon: "globe.americas", window: "aprs-is-map")
                    shortcut("Kenwood APRS Map", icon: "radio", window: "kenwood-aprs")
                    shortcut("Radtel APRS Map", icon: "radio", window: "radtel-aprs")
                    shortcut("Aircraft Data Inbox", icon: "envelope", window: "vdl-inbox")
                    shortcut("GNSS Lab", icon: "location.north.line", window: "gps-lab")
                }

                sidebarSection("Channel Lists") {
                    shortcut("HF Aviation", icon: "airplane.circle", window: "hf-aviation")
                    #if !SKYWAVE_WITHOUT_ATSC
                    shortcut("Broadcast TV", icon: "tv", window: "broadcast-tv")
                    #endif
                    shortcut("CB Radio", icon: "radio", window: "cb-radio")
                    shortcut("GMRS", icon: "radio", window: "gmrs-radio")
                    shortcut("FRS", icon: "radio", window: "frs-radio")
                    shortcut("MURS", icon: "radio", window: "murs-radio")
                    shortcut("Railroad", icon: "tram", window: "railroad-radio")
                    shortcut("Marine VHF", icon: "radio", window: "marine-vhf")
                    shortcut("Amateur Radio", icon: "antenna.radiowaves.left.and.right", window: "amateur-radio")
                    shortcut("Amateur RTTY", icon: "text.alignleft", window: "rtty")
                    shortcut("Shortwave Guide", icon: "radio", window: "shortwave-guide")
                    shortcut("Digital Voice Hotspot", icon: "dot.radiowaves.left.and.right", window: "digital-voice-hotspot")
                    shortcut("Meshtastic Explorer", icon: "point.3.connected.trianglepath.dotted", window: "meshtastic-explorer")
                    shortcut("Wi-Fi", icon: "wifi", window: "wifi")
                    shortcut("Bluetooth", icon: "antenna.radiowaves.left.and.right", window: "bluetooth")
                }

                sidebarSection("D-STAR") {
                    shortcut("Kenwood Listening", icon: "waveform", window: "dstar-listening")
                    shortcut("Text / Data", icon: "text.bubble", window: "dstar-data")
                }

                sidebarSection("Nearby") {
                    shortcut("FCC Radio Listings", icon: "location", window: "nearby-radio")
                    shortcut("Amateur Repeaters", icon: "antenna.radiowaves.left.and.right", window: "nearby-repeaters")
                }

                sidebarSection("Spectrum") {
                    shortcut("U.S. Allocations", icon: "chart.bar.xaxis", window: "us-spectrum-chart")
                    shortcut("ARRL Band Chart", icon: "antenna.radiowaves.left.and.right", window: "arrl-spectrum-chart")
                    shortcut("RF Band Guide", icon: "chart.bar.xaxis", window: "rf-band-guide")
                    shortcut("Cellular Explorer", icon: "cellularbars", window: "cellular-explorer")
                }

                sidebarSection("Space Weather") {
                    shortcut("Space Weather Now", icon: "sun.max", window: "space-weather")
                    shortcut("WSPR Propagation Map", icon: "globe.americas", window: "wspr")
                    shortcut("Digital Modes Activity Map", icon: "globe.americas", window: "ft-activity")
                }

                sidebarSection("Emcom") {
                    shortcut("NWS Location Weather", icon: "cloud.sun.bolt", window: "nws-location-weather")
                    shortcut("Emergency Frequencies", icon: "cross.case", window: "emergency-frequencies")
                    shortcut("AUXFOG Field Guide", icon: "book.closed", window: "auxfog-guide")
                }

                sidebarSection("FCC and Radio News") {
                    shortcut("FCC Daily Digest", icon: "building.columns", window: "fcc-news")
                    shortcut("ARRL News", icon: "newspaper", window: "arrl-news")
                }

                sidebarSection("Software Credits") {
                    shortcut("Behind the Signal", icon: "waveform.path", window: "radio-software-credits")
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 192)
        .background(layout == .studio ? AnyShapeStyle(StudioDeskColors.rail) : AnyShapeStyle(.regularMaterial))
    }

    private var selectionColor: Color {
        layout == .studio ? StudioDeskColors.highlight : .cyan
    }

    private func sidebarSection<Content: View>(_ title: String, icon: String? = nil,
                                               @ViewBuilder content: () -> Content) -> some View {
        let expanded = layout == .studio ? expandedStudioSections.contains(title) : !collapsedSidebarSections.contains(title)
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                if layout == .studio { expandedStudioSections.formSymmetricDifference([title]) }
                else { collapsedSidebarSections.formSymmetricDifference([title]) }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .frame(width: 10)
                        .accessibilityHidden(true)
                    if let icon { Label(title, systemImage: icon) }
                    else { Text(title).fontWeight(.semibold) }
                    Spacer(minLength: 0)
                }
                .font(layout == .studio ? .callout : .caption)
                .foregroundStyle(.secondary)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityAddTraits(.isHeader)
            if expanded { content() }
        }
    }

    private func shortcut(_ title: String, icon: String, window: String) -> some View {
        Button { openWindow(id: window) } label: {
            Group {
                if icon == "satellite" {
                    Label {
                        Text(title)
                    } icon: {
                        Image("SatelliteIcon")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 16, height: 16)
                    }
                }
                else { Label(title, systemImage: icon) }
            }
                .labelStyle(.titleAndIcon)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .help("Open \(title)")
    }

}
