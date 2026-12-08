import Combine
import Foundation

/// A saved incoming subscription, independent of login identity and server.
struct APRSISFeedPreset: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let subscription: APRSISSubscription

    static func make(id: UUID = UUID(), name: String, subscription: APRSISSubscription) throws -> Self {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 40, trimmed.utf8.count <= 160,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw APRSISConfigurationError.invalid("Use a preset name of 1–40 characters without line breaks or control characters.")
        }
        return Self(id: id, name: trimmed, subscription: try subscription.validated())
    }

    var valid: Bool { (try? Self.make(id: id, name: name, subscription: subscription)) == self }
    fileprivate var nameKey: String { name.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX")) }
    var summary: String {
        var parts: [String] = []
        if let area = subscription.range {
            parts.append(String(format: "%d km near %.4f, %.4f", locale: Locale(identifier: "en_US_POSIX"),
                area.radiusKM, area.center.latitude, area.center.longitude))
        }
        if !subscription.callsigns.isEmpty { parts.append(subscription.callsigns.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
}

/// Device-local bounded persistence only. This store has no connection or radio.
@MainActor final class APRSISFeedPresetStore: ObservableObject {
    nonisolated static let maximumCount = 20
    private static let maximumBytes = 32_768
    private struct Archive: Codable {
        var version = 1
        let presets: [APRSISFeedPreset]
        var valid: Bool {
            version == 1 && presets.count <= APRSISFeedPresetStore.maximumCount
                && presets.allSatisfy(\.valid)
                && Set(presets.map(\.id)).count == presets.count
                && Set(presets.map(\.nameKey)).count == presets.count
        }
    }
    @Published private(set) var presets: [APRSISFeedPreset] = []
    @Published private(set) var loadIssue: String?
    var writable: Bool { loadIssue == nil }
    private let preferences: UserDefaults
    private let key: String

    init(preferences: UserDefaults = .standard, key: String) {
        self.preferences = preferences; self.key = key
        guard preferences.object(forKey: key) != nil else { return }
        guard let data = preferences.data(forKey: key), data.count <= Self.maximumBytes,
              let archive = try? JSONDecoder().decode(Archive.self, from: data), archive.valid else {
            loadIssue = "Saved feed presets could not be read. Their data has been kept. Reset Saved Presets to replace it."
            return
        }
        presets = archive.presets
    }

    @discardableResult func save(name: String, subscription: APRSISSubscription) throws -> UUID {
        try requireWritable()
        guard presets.count < Self.maximumCount else {
            throw APRSISConfigurationError.invalid("You can save up to 20 feed presets. Delete one before adding another.")
        }
        let preset = try APRSISFeedPreset.make(name: name, subscription: subscription)
        try requireUnique(preset)
        try persist(presets + [preset])
        return preset.id
    }

    func update(id: UUID, subscription: APRSISSubscription) throws {
        try requireWritable()
        guard let index = presets.firstIndex(where: { $0.id == id }) else { throw missing() }
        var next = presets
        next[index] = try .make(id: id, name: next[index].name, subscription: subscription)
        try persist(next)
    }

    func rename(id: UUID, name: String) throws {
        try requireWritable()
        guard let index = presets.firstIndex(where: { $0.id == id }) else { throw missing() }
        let preset = try APRSISFeedPreset.make(id: id, name: name, subscription: presets[index].subscription)
        try requireUnique(preset)
        var next = presets; next[index] = preset
        try persist(next)
    }

    func remove(id: UUID) throws {
        try requireWritable()
        guard presets.contains(where: { $0.id == id }) else { throw missing() }
        try persist(presets.filter { $0.id != id })
    }

    func resetUnreadable() throws {
        guard !writable else { return }
        try persist([])
        loadIssue = nil
    }

    private func requireWritable() throws {
        guard writable else { throw APRSISConfigurationError.invalid("Reset the unreadable saved presets before making changes.") }
    }
    private func requireUnique(_ preset: APRSISFeedPreset) throws {
        guard !presets.contains(where: { $0.id != preset.id && $0.nameKey == preset.nameKey }) else {
            throw APRSISConfigurationError.invalid("A preset with this name already exists. Choose another name or update the selected preset.")
        }
    }
    private func missing() -> APRSISConfigurationError { .invalid("This saved feed no longer exists.") }
    private func persist(_ next: [APRSISFeedPreset]) throws {
        let archive = Archive(presets: next)
        guard archive.valid else { throw APRSISConfigurationError.invalid("Invalid saved feed presets.") }
        let data = try JSONEncoder().encode(archive)
        guard data.count <= Self.maximumBytes else { throw APRSISConfigurationError.invalid("Saved feed presets exceed their storage limit.") }
        preferences.set(data, forKey: key)
        presets = next
    }
}
