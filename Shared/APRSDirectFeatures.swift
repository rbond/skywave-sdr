import Foundation
import Combine
import UserNotifications

enum APRSStationFilter: String, CaseIterable, Identifiable {
    case recent = "Recent", today = "Today", moving = "Moving", favorites = "Favorites"
    var id: Self { self }
}

struct APRSDirectArchive: Codable {
    let version: Int
    let history: APRSStationHistory
    let packetCount: Int
    var valid: Bool { version == 1 && packetCount >= history.recent.count && packetCount <= 1_000_000_000 && history.validArchive }
}

extension APRSStationHistory {
    var validArchive: Bool {
        func valid(_ packet: APRSPacket) -> Bool {
            packet.time.timeIntervalSince1970.isFinite && packet.source.utf8.count <= 40
                && packet.destination.utf8.count <= 40 && packet.path.count <= 8
                && packet.path.allSatisfy { $0.utf8.count <= 40 } && packet.body.utf8.count <= 512
                && (packet.position?.valid ?? true) && (packet.object?.utf8.count ?? 0) <= 80
        }
        return stations.count <= 500 && recent.count <= 400 && recent.allSatisfy(valid)
            && stations.allSatisfy { key, station in
                key == station.id && key.utf8.count <= 160 && valid(station.packet)
                    && (station.position?.valid ?? true) && station.trail.count <= 32
                    && station.trail.allSatisfy { $0.position.valid && $0.time.timeIntervalSince1970.isFinite }
            }
    }
    var tnc2Export: String {
        recent.reversed().map { "\($0.source)>\($0.destination)\($0.path.map { "," + $0 }.joined()):\($0.body)" }.joined(separator: "\n") + "\n"
    }
    var stationCSV: String {
        func field(_ text: String, protectFormula: Bool = true) -> String {
            // Also prevent spreadsheet formula execution when opening a station's comment.
            let safe = protectFormula && ["=", "+", "-", "@", "\t", "\r"].contains(String(text.prefix(1))) ? "'" + text : text
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let date = ISO8601DateFormatter()
        return "Station,Last heard UTC,Latitude,Longitude,Weather,Latest packet\n" + stations.values.sorted { $0.id < $1.id }.map {
            [$0.id, date.string(from: $0.packet.time), $0.position.map { String($0.latitude) } ?? "",
             $0.position.map { String($0.longitude) } ?? "", $0.weatherSummary, $0.packet.body]
                .enumerated().map { field($0.element, protectFormula: $0.offset != 2 && $0.offset != 3) }.joined(separator: ",")
        }.joined(separator: "\n") + "\n"
    }
}

enum APRSMessageNotifications {
    static let category = "skywave.aprs.message"
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }
    static func post(_ record: APRSMessageRecord) {
        let content = UNMutableNotificationContent()
        content.title = "APRS · \(record.source)"
        content.body = record.text
        content.sound = .default
        content.categoryIdentifier = category
        content.userInfo = ["aprsSource": record.source]
        let request = UNNotificationRequest(identifier: "aprs-\(record.id)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}

@MainActor final class APRSMessageRoute: ObservableObject {
    static let shared = APRSMessageRoute()
    @Published private(set) var event: UUID?
    private(set) var source = ""
    func open(_ source: String) {
        guard let address = try? APRSAddress(source) else { return }
        self.source = address.text; event = UUID()
    }
    func clear() { event = nil }
}
