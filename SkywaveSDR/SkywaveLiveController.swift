import Foundation
import Combine

/// Sharing is a session-only, Mac-owned decision. No app preference, phone
/// pairing, listening command or monitor plan can start a publisher.
@MainActor final class SkywaveLiveController: ObservableObject {
    let session: RadioSession
    @Published private(set) var destination: LiveDestination = .local
    @Published private(set) var selected: [LiveSlot: RadioDevice] = [:]
    @Published private(set) var audio = Set<LiveSlot>()
    @Published private var gains: [String: LivePublisherGain] = [:]
    @Published private(set) var status: [LiveSlot: LivePublisherStatus] = [:]
    @Published private(set) var hasToken = false
    @Published private(set) var error: String?
    private var active: [LiveSlot: Publication] = [:]
    let contributions = LiveContributions()
    private var updates: AnyCancellable?

    private final class Publication {
        let input: LiveReceiverInputs
        let link: LivePublisherLink
        var permission: LiveAudioPermission?
        var task: Task<Void, Never>?

        @MainActor init(slot: LiveSlot, destination: LiveDestination, token: String) throws {
            input = LiveReceiverInputs()
            link = try LivePublisherLink(slot: slot, destination: destination, token: token)
        }
    }

    private let preferences: UserDefaults
    private let store: (LiveDestination) -> any LiveCredentialStore

    init(session: RadioSession, preferences: UserDefaults = .standard,
         store: @escaping (LiveDestination) -> any LiveCredentialStore = { LivePublisherCredential(destination: $0) }) {
        self.session = session
        self.preferences = preferences
        self.store = store
        updates = contributions.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    var sharing: Bool { !status.isEmpty || contributions.sharing }

    func stationTransport() throws -> LiveStationTransport {
        try LiveStationTransport(destination: destination, token: credential.load())
    }
    var uploadRate: Int { status.values.reduce(0) { $0 + $1.bytesPerSecond } }
    // The relay reports connected viewer sockets, shared between both slots.
    var viewerCount: Int { status.values.map(\.viewers).max() ?? 0 }
    private var credential: any LiveCredentialStore { store(destination) }

    func refreshCredential() {
        do {
            hasToken = try credential.exists()
            error = nil
        } catch {
            hasToken = false
            self.error = error.localizedDescription
        }
    }

    func changeDestination(_ next: LiveDestination) {
        guard !sharing, next != destination else { return }
        selected.removeAll()
        audio.removeAll()
        contributions.forgetReceipts()
        destination = next
        refreshCredential()
    }

    func saveToken(_ token: String) {
        guard !sharing else { return }
        do {
            try credential.save(token)
            contributions.forgetReceipts()
            refreshCredential()
        } catch { self.error = error.localizedDescription }
    }

    func removeToken() {
        stopAll()
        contributions.forgetReceipts()
        do {
            try credential.remove()
            refreshCredential()
        } catch { self.error = error.localizedDescription }
    }

    func select(_ device: RadioDevice?, for slot: LiveSlot) {
        guard active[slot] == nil, !contributions.using(slot), device == nil || device?.family == slot.family else { return }
        audio.remove(slot)
        selected[slot] = device
        if let device, gains[device.physicalIdentity] == nil {
            let saved = gainKey(device).flatMap { preferences.object(forKey: $0) as? Double }
            gains[device.physicalIdentity] = LivePublisherGain(saved ?? LivePublisherGain.defaultDB)
        }
    }

    // Identical RTL dongles can have connection-only identities. Keep those
    // separate in memory without saving a key that cannot be reused.
    private func gainKey(_ device: RadioDevice) -> String? {
        device.provisionalIdentity ? nil : "SkywaveLivePublisherGain." + device.discoveryKey
    }

    func publisherGain(for slot: LiveSlot) -> LivePublisherGain {
        selected[slot].flatMap { gains[$0.physicalIdentity] } ?? .init()
    }

    func setPublisherGain(_ dB: Double, for slot: LiveSlot) {
        guard let device = selected[slot] else { return }
        let gain = LivePublisherGain(dB)
        guard gains[device.physicalIdentity] != gain else { return }
        gains[device.physicalIdentity] = gain
        if let key = gainKey(device) { preferences.set(gain.decibels, forKey: key) }
    }

    func shareAudio(_ enabled: Bool, for slot: LiveSlot) {
        guard let publication = active[slot], enabled != audio.contains(slot) else { return }
        if enabled {
            publication.permission = LiveAudioPermission()
            audio.insert(slot)
        } else {
            audio.remove(slot)
            publication.permission?.revoke()
            publication.permission = nil
            publication.input.stop()
            status[slot]?.clearAudio()
        }
    }

    func start(_ slot: LiveSlot) {
        guard active[slot] == nil, let device = selected[slot],
              session.receiverDevices.contains(where: { $0.physicalIdentity == device.physicalIdentity && $0.family == slot.family })
        else { return }
        do {
            let publication = try Publication(slot: slot, destination: destination, token: credential.load())
            error = nil
            active[slot] = publication
            status[slot] = LivePublisherStatus()
            publication.task = Task { [weak self, weak publication] in
                while !Task.isCancelled {
                    guard let self, let publication, self.active[slot] === publication else { return }
                    let permission = publication.permission
                    let sample = publication.input.read(device, in: self.session, audio: permission != nil)
                    let next = await publication.link.offer(sample, audio: permission, gain: self.publisherGain(for: slot))
                    guard !Task.isCancelled, self.active[slot] === publication else { return }
                    // A fast off/on while awaiting the actor invalidates the old reading.
                    guard publication.permission === permission else { continue }
                    if self.status[slot] != next { self.status[slot] = next }
                    if next.phase == .rejected {
                        self.shareAudio(false, for: slot)
                        publication.input.stop()
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    func stop(_ slot: LiveSlot) {
        audio.remove(slot)
        guard let publication = active.removeValue(forKey: slot) else { return }
        publication.permission?.revoke()
        publication.task?.cancel()
        publication.input.stop()
        status[slot] = nil
        Task { await publication.link.stop() }
    }

    func stopAll() {
        contributions.stopAll()
        for slot in LiveSlot.allCases { stop(slot) }
    }
}

extension LiveSlot {
    var family: ReceiverFamily { self == .rtl ? .rtlSDR : .sdrplay }
}
