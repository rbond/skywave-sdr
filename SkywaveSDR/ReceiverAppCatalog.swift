import Foundation

/// The window identifier is also the stable key for app favorites.
struct ReceiverApp: Identifiable, Equatable, Sendable {
    let title: String
    let icon: String
    let id: String

    init(_ title: String, icon: String, window: String) {
        self.title = title
        self.icon = icon
        id = window
    }
}

struct ReceiverAppCategory: Identifiable, Equatable, Sendable {
    let title: String
    let icon: String
    let apps: [ReceiverApp]
    var id: String { title }
    var displayTitle: String { title == "WORKSPACE" ? "Workspace" : title }

    init(_ title: String, icon: String, apps: [ReceiverApp]) {
        self.title = title
        self.icon = icon
        self.apps = apps
    }
}

enum ReceiverAppCatalog {
    #if !SKYWAVE_WITHOUT_ATSC
    private static let television: [ReceiverApp] = [
        .init("Broadcast TV", icon: "tv", window: "broadcast-tv")
    ]
    #else
    private static let television: [ReceiverApp] = []
    #endif

    static let categories: [ReceiverAppCategory] = [
        .init("WORKSPACE", icon: "square.grid.2x2", apps: [
            .init("Receiver Setup", icon: "cable.connector", window: "receiver-setup"),
            .init("iPhone Remote", icon: "iphone", window: "iphone-remote"),
            .init("Local Listening Guide", icon: "map", window: "listening-guide"),
            .init("Signal Discovery", icon: "scope", window: "signal-discovery"),
            .init("Signal ID", icon: "waveform", window: "signal-id"),
            .init("SSTV Decode", icon: "photo.on.rectangle", window: "sstv-decode"),
            .init("Transmission Inbox", icon: "tray", window: "transmission-inbox"),
            .init("Background Monitoring", icon: "waveform.badge.magnifyingglass", window: "background-monitoring"),
            .init("Activity Calendar", icon: "calendar", window: "activity-calendar"),
            .init("Net Schedule", icon: "calendar.badge.clock", window: "net-schedule"),
        ]),
        .init("Scan", icon: "viewfinder", apps: [
            .init("Broadcast FM", icon: "magnifyingglass", window: "fm-scan"),
            .init("Broadcast AM", icon: "magnifyingglass", window: "am-scan"),
            .init("Scan My Pins", icon: "pin.circle", window: "scan-pins"),
            .init("Antenna A/B Test", icon: "antenna.radiowaves.left.and.right", window: "antenna-test"),
        ]),
        .init("Weather", icon: "cloud.sun", apps: [
            .init("NOAA Weather Radio", icon: "cloud.bolt.rain", window: "noaa-wx"),
            .init("Aviation WX", icon: "airplane", window: "aviation-wx"),
            .init("HD Weather/Traffic", icon: "cloud.rain", window: "hd-weather"),
            .init("GOES Satellite Weather", icon: "globe.americas.fill", window: "goes-weather"),
            .init("Backyard Sensors", icon: "thermometer.medium", window: "weather-sensors"),
            .init("Marine Warning Inbox", icon: "envelope", window: "navtex-inbox"),
            .init("Weather Balloon Tracker", icon: "balloon", window: "balloon-tracker"),
            .init("Cockpit Weather", icon: "cloud.rain", window: "uat-weather"),
            .init("Shortwave Weather Fax", icon: "photo.on.rectangle", window: "weather-fax"),
        ]),
        .init("Positioning", icon: "location", apps: [
            .init("Sat Pass Planner", icon: "satellite", window: "satellite-planner"),
            .init("Live Aircraft Map", icon: "airplane", window: "aircraft-map"),
            .init("ACARS Inbox", icon: "envelope", window: "acars-inbox"),
            .init("Live Ship Map", icon: "sailboat", window: "ais-map"),
            .init("Local APRS Map", icon: "antenna.radiowaves.left.and.right", window: "aprs-map"),
            .init("APRS-IS Map", icon: "globe.americas", window: "aprs-is-map"),
            .init("Kenwood APRS Map", icon: "radio", window: "kenwood-aprs"),
            .init("Radtel APRS Map", icon: "radio", window: "radtel-aprs"),
            .init("Aircraft Data Inbox", icon: "envelope", window: "vdl-inbox"),
            .init("GNSS Lab", icon: "location.north.line", window: "gps-lab"),
        ]),
        .init("Channel Lists", icon: "list.bullet", apps: [
            .init("HF Aviation", icon: "airplane.circle", window: "hf-aviation"),
        ] + television + [
            .init("CB Radio", icon: "radio", window: "cb-radio"),
            .init("GMRS", icon: "radio", window: "gmrs-radio"),
            .init("FRS", icon: "radio", window: "frs-radio"),
            .init("MURS", icon: "radio", window: "murs-radio"),
            .init("Railroad", icon: "tram", window: "railroad-radio"),
            .init("Marine VHF", icon: "radio", window: "marine-vhf"),
            .init("Amateur Radio", icon: "antenna.radiowaves.left.and.right", window: "amateur-radio"),
            .init("Amateur RTTY", icon: "text.alignleft", window: "rtty"),
            .init("Shortwave Guide", icon: "radio", window: "shortwave-guide"),
            .init("Digital Voice Hotspot", icon: "dot.radiowaves.left.and.right", window: "digital-voice-hotspot"),
            .init("Meshtastic Explorer", icon: "point.3.connected.trianglepath.dotted", window: "meshtastic-explorer"),
            .init("Wi-Fi", icon: "wifi", window: "wifi"),
            .init("Bluetooth", icon: "antenna.radiowaves.left.and.right", window: "bluetooth"),
        ]),
        .init("D-STAR", icon: "waveform", apps: [
            .init("Kenwood Listening", icon: "waveform", window: "dstar-listening"),
            .init("Text / Data", icon: "text.bubble", window: "dstar-data"),
        ]),
        .init("Nearby", icon: "mappin.and.ellipse", apps: [
            .init("FCC Radio Listings", icon: "location", window: "nearby-radio"),
            .init("Amateur Repeaters", icon: "antenna.radiowaves.left.and.right", window: "nearby-repeaters"),
        ]),
        .init("Spectrum", icon: "chart.bar", apps: [
            .init("U.S. Allocations", icon: "chart.bar.xaxis", window: "us-spectrum-chart"),
            .init("ARRL Band Chart", icon: "antenna.radiowaves.left.and.right", window: "arrl-spectrum-chart"),
            .init("RF Band Guide", icon: "chart.bar.xaxis", window: "rf-band-guide"),
            .init("Cellular Explorer", icon: "cellularbars", window: "cellular-explorer"),
        ]),
        .init("Space Weather", icon: "sun.max", apps: [
            .init("Space Weather Now", icon: "sun.max", window: "space-weather"),
            .init("WSPR Propagation Map", icon: "globe.americas", window: "wspr"),
            .init("Digital Modes Activity Map", icon: "globe.americas", window: "ft-activity"),
        ]),
        .init("Emcom", icon: "cross.case", apps: [
            .init("NWS Location Weather", icon: "cloud.sun.bolt", window: "nws-location-weather"),
            .init("Emergency Frequencies", icon: "cross.case", window: "emergency-frequencies"),
            .init("AUXFOG Field Guide", icon: "book.closed", window: "auxfog-guide"),
        ]),
        .init("FCC and Radio News", icon: "newspaper", apps: [
            .init("FCC Daily Digest", icon: "building.columns", window: "fcc-news"),
            .init("ARRL News", icon: "newspaper", window: "arrl-news"),
        ]),
        .init("Software Credits", icon: "info.circle", apps: [
            .init("Behind the Signal", icon: "waveform.path", window: "radio-software-credits"),
        ]),
    ]

    static let apps = categories.flatMap(\.apps)
    static let byID = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })

    // Match names, category titles and window aliases, including "wifi" and "dstar".
    private static let index = categories.flatMap { category in
        category.apps.map { app in
            let alias = switch app.id {
            case "nearby-radio": "Nearby Public Safety Radio"
            case "sstv-decode": "Slow-Scan Television"
            default: ""
            }
            return (app, [app.title, category.title, app.id, alias].map(normalized).joined(separator: " "))
        }
    }

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
    }

    static func search(_ query: String) -> [ReceiverApp] {
        let words = query.split(whereSeparator: \.isWhitespace).map { normalized(String($0)) }.filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        return index.compactMap { app, text in words.allSatisfy(text.contains) ? app : nil }
    }
}

/// A Mac-only preference independent of station pins and location profiles.
/// Keep hidden edition-specific IDs in storage so editing a different favorite
/// in a reduced edition does not erase the user's full-edition choices.
struct ReceiverAppFavorites: RawRepresentable, Equatable, Sendable {
    static let preferenceKey = "StudioFavoriteApps"
    private var ids: [String]
    var rawValue: String { ids.joined(separator: ",") }
    var apps: [ReceiverApp] { ids.compactMap { ReceiverAppCatalog.byID[$0] } }

    init() {
        ids = ["signal-id", "aircraft-map", "aprs-map", "transmission-inbox"]
    }

    init(rawValue: String) {
        var seen = Set<String>()
        ids = rawValue.split(separator: ",").map(String.init).filter { seen.insert($0).inserted }
    }

    func contains(_ app: ReceiverApp) -> Bool { ids.contains(app.id) }

    mutating func toggle(_ app: ReceiverApp) {
        if let index = ids.firstIndex(of: app.id) { ids.remove(at: index) }
        else { ids.insert(app.id, at: 0) }
    }

    mutating func move(_ app: ReceiverApp, by offset: Int) {
        let visible = apps
        guard let index = visible.firstIndex(of: app), visible.indices.contains(index + offset),
              let source = ids.firstIndex(of: app.id),
              let destination = ids.firstIndex(of: visible[index + offset].id) else { return }
        ids.swapAt(source, destination)
    }
}
