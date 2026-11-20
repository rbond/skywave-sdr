import Foundation

struct HFAviationRegion: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let latitude: Double
    let longitude: Double
}

struct HFAviationSource: Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let edition: String
    let url: URL
}

enum HFAviationService: String, Codable, CaseIterable, Identifiable, Sendable {
    case voice = "Air-ground voice", volmet = "VOLMET weather"
    var id: Self { self }
}

struct HFAviationGroup: Codable, Identifiable, Sendable {
    let id: String
    let regions: [String]
    let service: HFAviationService
    let network: String
    let station: String
    let allocation: Bool
    let hours: String
    let schedule: String
    let notes: String
    let sourceID: String
    let frequenciesKHz: [UInt32]
}

struct HFAviationChannel: Identifiable, Sendable {
    let group: HFAviationGroup
    let frequency: UInt32
    var id: String { "\(group.id)-\(frequency)" }
    var frequencyLabel: String { "\(frequency / 1_000) kHz" }
    var title: String { group.station.isEmpty ? group.network : group.station }
    var searchText: String { "\(group.network) \(group.station) \(group.service.rawValue) \(frequencyLabel) \(group.regions.joined(separator: " "))" }
}

struct HFAviationDirectory: Codable, Sendable {
    let verifiedDate: String
    let regions: [HFAviationRegion]
    let sources: [HFAviationSource]
    let groups: [HFAviationGroup]

    static func load(url: URL? = Bundle.main.url(forResource: "HFAviationChannels", withExtension: "json")) throws -> Self {
        guard let url else { throw CocoaError(.fileNoSuchFile) }
        let directory = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        let regionIDs = Set(directory.regions.map(\.id)), sourceIDs = Set(directory.sources.map(\.id))
        guard regionIDs.count == directory.regions.count, sourceIDs.count == directory.sources.count,
              Set(directory.groups.map(\.id)).count == directory.groups.count,
              directory.regions.allSatisfy({ (-90...90).contains($0.latitude) && (-180...180).contains($0.longitude) }),
              directory.groups.allSatisfy({ !$0.regions.isEmpty && Set($0.regions).isSubset(of: regionIDs) && sourceIDs.contains($0.sourceID) &&
                  !$0.frequenciesKHz.isEmpty && Set($0.frequenciesKHz).count == $0.frequenciesKHz.count &&
                  $0.frequenciesKHz.allSatisfy({ (2_000...30_000).contains($0) }) }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return directory
    }

    func channels(region: String, service: HFAviationService? = nil, network: String = "", query: String = "") -> [HFAviationChannel] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var result: [HFAviationChannel] = []
        for group in groups where group.regions.contains(region) {
            guard service == nil || group.service == service, network.isEmpty || group.network == network else { continue }
            for khz in group.frequenciesKHz {
                let channel = HFAviationChannel(group: group, frequency: khz * 1_000)
                if search.isEmpty || channel.searchText.localizedStandardContains(search) { result.append(channel) }
            }
        }
        return result.sorted { $0.frequency == $1.frequency ? $0.id < $1.id : $0.frequency < $1.frequency }
    }
}
