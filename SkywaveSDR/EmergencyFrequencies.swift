import Foundation
import Combine

enum EmergencyFrequencyChart: String, CaseIterable, Identifiable {
    case emergency = "Emergency & Services"
    case listening = "Ham & Listening"
    case hf = "HF Bands"

    var id: Self { self }

    var storageKey: String {
        switch self {
        case .emergency: "emergency"
        case .listening: "listening"
        case .hf: "hf"
        }
    }

    var title: String {
        switch self {
        case .emergency: "Ham Radio Emergency Frequencies"
        case .listening: "Complete Ham Radio Frequency Chart"
        case .hf: "HF Bands – The World Stage"
        }
    }

    var entries: [EmergencyFrequencyEntry] {
        switch self {
        case .emergency: [
            .init("34.90 MHz", "National Guard nationwide emergency channel."),
            .init("39.46 MHz", "Local and state police emergency communications."),
            .init("47.42 MHz", "Red Cross nationwide relief operations."),
            .init("52.525 MHz", "Six-meter amateur FM calling; especially active during exceptional propagation."),
            .init("121.50 MHz", "International aeronautical emergency frequency."),
            .init("138.225 MHz", "FEMA primary disaster relief channel."),
            .init("146.52 MHz", "Two-meter amateur simplex communications."),
            .init("151.625 MHz", "Mobile businesses, including circuses, exhibitions, trade shows, and sports teams. Also 154.57 and 154.60 MHz."),
            .init("154.28 MHz", "Local fire department emergency communications. Also 154.265 and 154.295 MHz."),
            .init("155.160 MHz", "Local and state search and rescue operations."),
            .init("155.475 MHz", "Local and state police emergency communications."),
            .init("156.75 MHz", "International maritime weather alerts."),
            .init("156.80 MHz", "International maritime distress, calling, and safety."),
            .init("162.40–162.55 MHz", "NOAA weather broadcasts and bulletins. Also listed: 163.275 MHz."),
            .init("163.4875 MHz", "National Guard nationwide emergency channel."),
            .init("163.5125 MHz", "Armed forces national disaster preparedness."),
            .init("164.50 MHz", "Department of Housing and Urban Development national communications."),
            .init("168.55 MHz", "Federal civilian agency emergencies and disasters. The same entry also lists 243.00 MHz for military aviation emergencies."),
            .init("259.70 / 296.80 MHz", "Space Shuttle re-entry and landing communications (historical)."),
            .init("311.00 / 319.40 MHz", "U.S. Air Force in-flight channels."),
            .init("317.70 / 317.80 MHz", "U.S. Coast Guard aviation channels."),
            .init("340.20 MHz", "U.S. Navy aviation channel."),
            .init("409.20 MHz", "Interstate Commerce Commission national communications (historical agency)."),
            .init("409.625 MHz", "Department of State national communications."),
            .init("462.675 MHz", "GMRS emergency communications and traveler assistance.")
        ]
        case .listening: [
            .init("162.400–162.550 MHz", "NOAA Weather Radio · seven weather channels."),
            .init("146.520 MHz", "Two-meter national simplex calling · VHF."),
            .init("446.000 MHz", "70-centimeter national simplex calling · UHF."),
            .init("52.525 MHz", "Six-meter FM calling · VHF."),
            .init("29.600 MHz", "Ten-meter FM calling · HF."),
            .init("118.000–137.000 MHz", "Civil aviation band · air–ground and ground dispatch."),
            .init("121.500 MHz", "Aviation emergency · receive only."),
            .init("156.800 MHz", "Marine channel 16 · distress and calling."),
            .init("27.065 MHz", "CB channel 9 · traditional emergency channel."),
            .init("155.160 MHz", "Land search and rescue · VHF."),
            .init("151.820 MHz", "MURS channel 1 · VHF.")
        ]
        case .hf: [
            .init("3.5–4.0 MHz", "80 meters · nighttime regional, best in winter."),
            .init("7.0–7.3 MHz", "40 meters · reliable long-distance (DX) band, day and night."),
            .init("14.0–14.35 MHz", "20 meters · daytime long-distance (DX) communications."),
            .init("21.0–21.45 MHz", "15 meters · excellent at solar maximum."),
            .init("28.0–29.7 MHz", "10 meters · includes an FM repeater segment; sporadic E at solar minimum.")
        ]
        }
    }
}

struct EmergencyFrequencyEntry: Identifiable, Codable, Equatable {
    let id: UUID
    var frequency: String
    var usage: String

    init(_ frequency: String, _ usage: String, id: UUID = UUID()) {
        self.id = id
        self.frequency = frequency
        self.usage = usage
    }

    func matches(_ query: String) -> Bool {
        frequency.localizedStandardContains(query) || usage.localizedStandardContains(query)
    }
}

@MainActor
final class EmergencyFrequencyStore: ObservableObject {
    private struct Document: Codable {
        var version = 1
        var charts: [String: [EmergencyFrequencyEntry]]
    }

    enum StoreError: LocalizedError {
        case requiredFields, unreadable, unsupportedVersion

        var errorDescription: String? {
            switch self {
            case .requiredFields: "Enter both a frequency and its usage."
            case .unreadable: "Saved entries could not be loaded. Retry loading before making changes."
            case .unsupportedVersion: "These entries were saved by a newer version of Skywave."
            }
        }
    }

    nonisolated static var defaultURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Skywave SDR/Emcom/frequencies.json")
    }

    @Published private(set) var loadError: String?
    @Published private var charts: [String: [EmergencyFrequencyEntry]] = [:]
    private let url: URL

    init(url: URL = EmergencyFrequencyStore.defaultURL) {
        self.url = url
        reload()
    }

    func entries(for chart: EmergencyFrequencyChart) -> [EmergencyFrequencyEntry] {
        charts[chart.storageKey] ?? []
    }

    func reload() {
        do {
            var loaded = Dictionary(uniqueKeysWithValues: EmergencyFrequencyChart.allCases.map {
                ($0.storageKey, $0.entries)
            })
            if FileManager.default.fileExists(atPath: url.path) {
                let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
                guard document.version == 1 else { throw StoreError.unsupportedVersion }
                for (key, entries) in document.charts {
                    guard Set(entries.map(\.id)).count == entries.count else { throw StoreError.unreadable }
                    loaded[key] = try entries.map(Self.validated)
                }
            }
            charts = loaded
            loadError = nil
        } catch {
            if charts.isEmpty {
                charts = Dictionary(uniqueKeysWithValues: EmergencyFrequencyChart.allCases.map {
                    ($0.storageKey, $0.entries)
                })
            }
            loadError = "Couldn’t load saved frequencies: \(error.localizedDescription)"
        }
    }

    func save(_ entry: EmergencyFrequencyEntry, in chart: EmergencyFrequencyChart) throws {
        let entry = try Self.validated(entry)
        var updated = charts
        var entries = self.entries(for: chart)
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[index] = entry
        } else {
            entries.append(entry)
        }
        updated[chart.storageKey] = entries
        try persist(updated)
    }

    func delete(_ entry: EmergencyFrequencyEntry, from chart: EmergencyFrequencyChart) throws {
        var updated = charts
        updated[chart.storageKey] = entries(for: chart).filter { $0.id != entry.id }
        try persist(updated)
    }

    private static func validated(_ entry: EmergencyFrequencyEntry) throws -> EmergencyFrequencyEntry {
        let frequency = entry.frequency.trimmingCharacters(in: .whitespacesAndNewlines)
        let usage = entry.usage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !frequency.isEmpty, !usage.isEmpty else { throw StoreError.requiredFields }
        return EmergencyFrequencyEntry(frequency, usage, id: entry.id)
    }

    private func persist(_ updated: [String: [EmergencyFrequencyEntry]]) throws {
        guard loadError == nil else { throw StoreError.unreadable }
        let data = try JSONEncoder().encode(Document(charts: updated))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        charts = updated
    }
}
