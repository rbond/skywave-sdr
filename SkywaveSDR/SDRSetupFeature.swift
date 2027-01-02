import Foundation

enum SDRSetupReceiverKind: Equatable, Sendable {
    case rtlSDR, rtlSDRBlogV4, sdrplay

    var supportsHF: Bool { self == .rtlSDRBlogV4 || self == .sdrplay }
}

enum SDRSetupFeatureGroup: String, CaseIterable, Identifiable, Sendable {
    case essentials, scansAndChannels, weather, aviationAndMarine, signals

    var id: String { rawValue }
    var title: String {
        switch self {
        case .essentials: "Getting started"
        case .scansAndChannels: "Scans & channel lists"
        case .weather: "Weather"
        case .aviationAndMarine: "Aviation & marine"
        case .signals: "Signal exploration"
        }
    }
}

/// Navigation metadata. Listing or opening a feature never starts a radio.
/// Busy sessions, selected antenna inputs and optional decoder installation are
/// checked by each feature when the operator chooses to receive.
struct SDRSetupFeature: Identifiable, Equatable, Sendable {
    let windowID: String
    let title: String
    let detail: String
    let group: SDRSetupFeatureGroup
    var id: String { windowID }

    static var broadcastTVIncluded: Bool {
        #if SKYWAVE_WITHOUT_ATSC
        false
        #else
        true
        #endif
    }

    static func available(for kind: SDRSetupReceiverKind, rtlReceiverCount: Int,
                          includesBroadcastTV: Bool = broadcastTVIncluded) -> [Self] {
        let hf = kind.supportsHF
        let singleRTLOrSDRplay = kind == .sdrplay || rtlReceiverCount == 1
        var features: [Self] = [
            .init(windowID: "receiver", title: "Receiver Desk",
                  detail: "Listen, tune and inspect the selected receiver’s spectrum, waterfall and signal controls.", group: .essentials),
            .init(windowID: "ft-activity", title: "Digital Modes",
                  detail: hf ? "Receive FT8 and other supported digital modes with a suitable antenna."
                    : "Choose a supported band, including VHF/UHF digital-mode presets, and a suitable antenna.", group: .essentials)
        ]
        if hf {
            features.append(.init(windowID: "wspr", title: "WSPR Map",
                                  detail: "Receive WSPR on the supported HF bands and map decoded propagation reports.", group: .essentials))
        }
        features.append(.init(windowID: "aprs-map", title: "Local APRS Map",
                              detail: "Receive and map local 1200-baud APRS packets. SDR reception cannot transmit messages or beacons.", group: .essentials))
        if singleRTLOrSDRplay {
            features.append(.init(windowID: "gps-lab", title: "GNSS Lab",
                                  detail: kind == .sdrplay
                                    ? "Inspect supported satellite navigation signals, including GLONASS, with a suitable active antenna."
                                    : "Inspect supported satellite navigation signals with one connected RTL-SDR and a suitable active antenna. GLONASS requires SDRplay.", group: .essentials))
        }

        features.append(.init(windowID: "fm-scan", title: "Broadcast FM Scan",
                              detail: "Scan the FM band and inspect station candidates and broadcast information.", group: .scansAndChannels))
        if hf {
            features.append(.init(windowID: "am-scan", title: "Broadcast AM Scan",
                                  detail: "Scan medium-wave AM broadcasts with an appropriate HF antenna.", group: .scansAndChannels))
        }
        features += [
            .init(windowID: "scan-pins", title: "Scan My Pins",
                  detail: "Scan saved channels within this receiver’s tuning range.", group: .scansAndChannels),
            .init(windowID: "antenna-test", title: "Antenna A/B Test",
                  detail: "Measure the same channels with each antenna and compare reception.", group: .scansAndChannels),
            .init(windowID: "amateur-radio", title: "Amateur Radio",
                  detail: "Browse amateur channels and choose a band supported by the receiver and antenna.", group: .scansAndChannels),
            .init(windowID: "rtty", title: "Amateur RTTY",
                  detail: "Decode amateur radioteletype. Choose a supported band; VHF/UHF presets are available.", group: .scansAndChannels),
            .init(windowID: "cb-radio", title: "CB Radio",
                  detail: "Listen to 27 MHz CB channels with a receiver and antenna that cover the selected channel.", group: .scansAndChannels),
            .init(windowID: "gmrs-radio", title: "GMRS Radio",
                  detail: "Listen to GMRS channels and inspect channel activity.", group: .scansAndChannels),
            .init(windowID: "frs-radio", title: "FRS Radio",
                  detail: "Listen to FRS channels and inspect channel activity.", group: .scansAndChannels),
            .init(windowID: "murs-radio", title: "MURS Radio",
                  detail: "Listen to MURS channels and inspect channel activity.", group: .scansAndChannels),
            .init(windowID: "railroad-radio", title: "Railroad Radio",
                  detail: "Listen to railroad channels and inspect channel activity.", group: .scansAndChannels),
            .init(windowID: "marine-vhf", title: "Marine VHF",
                  detail: "Listen to marine VHF channels and inspect channel activity.", group: .scansAndChannels),
            .init(windowID: "noaa-wx", title: "NOAA Weather Radio",
                  detail: "Listen to NOAA weather broadcasts and receive supported SAME alerts.", group: .weather),
            .init(windowID: "aviation-wx", title: "Aviation WX",
                  detail: "Find airport weather frequencies and listen to aviation AM broadcasts.", group: .weather),
            .init(windowID: "hd-weather", title: "HD Weather/Traffic",
                  detail: "Receive HERE weather and traffic images from supported local HD Radio stations, with map and image views.", group: .weather),
            .init(windowID: "weather-sensors", title: "Backyard Sensors",
                  detail: "Receive supported 433.92 or 915 MHz sensors with the matching antenna.", group: .weather),
            .init(windowID: "balloon-tracker", title: "Weather Balloon Tracker",
                  detail: "Track supported RS41 radiosondes near 403 MHz. Configure the decoder tools in the tracker.", group: .weather)
        ]
        if singleRTLOrSDRplay {
            features.append(.init(windowID: "goes-weather", title: "GOES Satellite Weather",
                                  detail: "Receive 1.69 GHz satellite images with SatDump, a suitable dish or grid antenna and a filtered low-noise amplifier.", group: .weather))
        }
        if hf {
            features.append(.init(windowID: "weather-fax", title: "Shortwave Weather Fax",
                                  detail: "Receive marine weather charts from HF fax broadcasts with a suitable antenna.", group: .weather))
        }
        features += [
            .init(windowID: "aircraft-map", title: "Live Aircraft Map",
                  detail: "Receive nearby aircraft ADS-B transmissions at 1090 MHz.", group: .aviationAndMarine),
            .init(windowID: "acars-inbox", title: "ACARS Inbox",
                  detail: "Receive supported VHF aircraft ACARS messages using the configured decoder.", group: .aviationAndMarine),
            .init(windowID: "vdl-inbox", title: "Aircraft Data Inbox",
                  detail: "Receive VDL Mode 2 aircraft data using the configured decoder.", group: .aviationAndMarine),
            .init(windowID: "uat-weather", title: "Cockpit Weather",
                  detail: "Receive 978 MHz UAT weather and traffic broadcasts within ground-station range.", group: .aviationAndMarine),
            .init(windowID: "ais-map", title: "Live Ship Map",
                  detail: "Receive nearby marine AIS transmissions and map decoded vessels.", group: .aviationAndMarine)
        ]
        if hf {
            features += [
                .init(windowID: "hf-aviation", title: "HF Aviation",
                      detail: "Listen to HF aviation voice and VOLMET broadcasts with a suitable HF antenna.", group: .aviationAndMarine),
                .init(windowID: "navtex-inbox", title: "Marine Warning Inbox",
                      detail: "Receive 518 kHz NAVTEX warnings with an appropriate low-frequency antenna.", group: .aviationAndMarine)
            ]
        }
        features.append(.init(windowID: "sstv-decode", title: "SSTV Decode",
                              detail: "Tune and listen in Receiver Desk, then decode slow-scan TV pictures from the live audio.", group: .signals))
        features.append(.init(windowID: "cellular-explorer", title: "Cellular Explorer",
                              detail: kind == .sdrplay
                                ? "Inspect 600, 700, 850 and 1900 MHz cellular downlink activity. This does not decode calls or messages."
                                : "Inspect 600, 700 and 850 MHz cellular downlink activity. 1900 MHz PCS requires SDRplay.", group: .signals))
        if hf {
            features.append(.init(windowID: "shortwave-guide", title: "Shortwave Guide",
                                  detail: "Find scheduled international broadcasts and tune them with a suitable HF antenna.", group: .signals))
        }
        if kind == .sdrplay, includesBroadcastTV, broadcastTVIncluded {
            features.append(.init(windowID: "broadcast-tv", title: "Broadcast TV",
                                  detail: "Receive ATSC 1.0 broadcasts with the included TV feature, a configured decoder and Antenna A or B.", group: .signals))
        }
        return features
    }
}
