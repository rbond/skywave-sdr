import Foundation

struct GPSNavigationData: Equatable {
    struct Orbit: Identifiable, Equatable {
        enum Kind: Equatable {
            case almanac, ephemeris

            var fields: [String] {
                switch self {
                case .almanac:
                    ["Health code", "GPS week", "Semi-major axis (m)", "Eccentricity", "Inclination (rad)",
                     "Ascending node (rad)", "Argument of perigee (rad)", "Mean anomaly (rad)",
                     "Ascending node rate (rad/s)", "Reference time (s of week)", "Clock bias (s)", "Clock drift (s/s)"]
                case .ephemeris:
                    ["IODE", "IODC", "Accuracy index", "Health code", "Toe (decoder epoch s)", "Toc (decoder epoch s)",
                     "Transmission time (decoder epoch s)", "Semi-major axis (m)", "Eccentricity", "Inclination (rad)",
                     "Ascending node (rad)", "Argument of perigee (rad)", "Mean anomaly (rad)",
                     "Mean motion correction (rad/s)", "Ascending node rate (rad/s)", "Inclination rate (rad/s)",
                     "Crc (m)", "Crs (m)", "Cuc (rad)", "Cus (rad)", "Cic (rad)", "Cis (rad)",
                     "Toe (s of week)", "Fit interval (h)", "Clock bias (s)", "Clock drift (s/s)",
                     "Clock drift rate (s/s²)", "Group delay (s)", "L2 code", "L2 data flag"]
                }
            }
        }

        let id: String
        let kind: Kind
        let values: [Double]
        var health: Double { values[kind == .almanac ? 0 : 3] }
        var referenceTime: Double { values[kind == .almanac ? 9 : 22] }
        var semiMajorAxis: Double { values[kind == .almanac ? 2 : 7] }
        var inclinationDegrees: Double { values[kind == .almanac ? 4 : 9] * 180 / .pi }
    }

    struct Subframe: Identifiable, Equatable {
        let id: Int
        let satellite: String
        let receiverTime: Double
        let number: Int
        let hex: String
    }

    struct BroadcastTime: Equatable {
        let satellite: String
        let secondsOfWeek: Int

        func utc(offset: Int) -> String {
            let seconds = (secondsOfWeek - offset + 86_400) % 86_400
            return String(format: "%02d:%02d:%02d UTC", seconds / 3_600, seconds / 60 % 60, seconds % 60)
        }
    }

    private(set) var almanac: [String: Orbit] = [:]
    private(set) var ephemeris: [String: Orbit] = [:]
    private(set) var subframes: [Subframe] = []
    private(set) var broadcastTime: BroadcastTime?
    private var broadcastReceiverTime: Double?
    private(set) var utcOffset: Int?
    private(set) var utcOffsetChanging = false
    static let subframeLimit = 120

    mutating func ingest(_ line: String) {
        guard line.hasPrefix("$ALM,") || line.hasPrefix("$EPH,") || line.hasPrefix("$NAV,"),
              line.utf8.count <= 1_024 else { return }
        let fields = line.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count >= 4, fields[3] == "L1CA", fields[2].first == "G",
              let prn = Int(fields[2].dropFirst()), (1...32).contains(prn),
              let time = Double(fields[1]), time.isFinite else { return }
        let satellite = String(format: "G%02d", prn)

        switch fields[0] {
        case "$ALM", "$EPH":
            let kind: Orbit.Kind = fields[0] == "$ALM" ? .almanac : .ephemeris
            let count = kind.fields.count
            guard fields.count == count + 4 else { return }
            let values = fields.dropFirst(4).compactMap { Double($0) }
            guard values.count == count, values.allSatisfy(\.isFinite) else { return }
            let orbit = Orbit(id: satellite, kind: kind, values: values)
            guard orbit.semiMajorAxis > 0 else { return }
            if kind == .almanac { almanac[satellite] = orbit }
            else { ephemeris[satellite] = orbit }
        case "$NAV":
            // Pocket SDR strips parity before logging GPS L1 C/A subframes.
            guard fields.count == 8, Int(fields[4]) == prn, fields[6] == "240",
                  fields[7].utf8.count == 60, fields[7].allSatisfy(\.isHexDigit),
                  let how = UInt32(fields[7].dropFirst(6).prefix(6), radix: 16) else { return }
            let number = Int((how >> 2) & 7)
            guard (1...5).contains(number) else { return }
            let nextSubframe = Int(how >> 7)
            if nextSubframe < 100_800 {
                // HOW names the start of the next six-second subframe.
                let seconds = (nextSubframe * 6 + 604_794) % 604_800
                if seconds != broadcastTime?.secondsOfWeek, broadcastReceiverTime.map({ time >= $0 }) ?? true {
                    broadcastTime = BroadcastTime(satellite: satellite, secondsOfWeek: seconds)
                    broadcastReceiverTime = time
                }
            }
            if number == 4, UInt8(fields[7].dropFirst(12).prefix(2), radix: 16) == 0x78,
               let offset = UInt8(fields[7].dropFirst(46).prefix(2), radix: 16),
               let scheduled = UInt8(fields[7].dropFirst(52).prefix(2), radix: 16),
               offset <= 64, scheduled <= 64 {
                // LNAV page 18, after removing word parity. Use its integer
                // UTC correction when it reports no pending leap change.
                utcOffsetChanging = offset != scheduled
                utcOffset = utcOffsetChanging ? nil : Int(offset)
            }
            let id = (subframes.last?.id ?? 0) + 1
            subframes.append(Subframe(id: id, satellite: satellite, receiverTime: time, number: number,
                                      hex: String(fields[7])))
            if subframes.count > Self.subframeLimit { subframes.removeFirst() }
        default:
            break
        }
    }
}
