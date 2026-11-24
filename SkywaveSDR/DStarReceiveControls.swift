import Combine
import Foundation

struct DStarListeningSelection: Identifiable, Codable, Equatable {
    let id: UUID
    let name: String
    let band: KenwoodBand
    let frequency: UInt32
    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 60 &&
            (try? DStarMode.validateFrequency(frequency, model: nil)) != nil
    }
}

/// Short, exclusive CAT transactions. Successful user changes stay on the radio;
/// failed/cancelled writes roll back before the serial lease is released.
@MainActor final class DStarReceiveControls: ObservableObject {
    @Published private(set) var busy = false
    @Published private(set) var snapshot: KenwoodSettings?
    @Published private(set) var portID = ""
    @Published private(set) var status = "Read Radio to check DV/DR receive controls."
    @Published private(set) var failed = false
    @Published private(set) var selections: [DStarListeningSelection] = []
    private let discover: @Sendable () -> [SerialPacketPort]
    private let connect: @Sendable (SerialPacketPort) throws -> any SerialPacketTransport
    private let preferences: UserDefaults
    private var task: Task<Void, Never>?
    private var worker: Task<KenwoodSettings, Error>?

    init(preferences: UserDefaults = .standard,
         discover: @escaping @Sendable () -> [SerialPacketPort] = { SerialPacketPort.discover() },
         connect: @escaping @Sendable (SerialPacketPort) throws -> any SerialPacketTransport = {
             try SerialPacketConnection(port: $0, baud: 9_600, allowWrites: true)
         }) {
        self.preferences = preferences; self.discover = discover; self.connect = connect
        if let data = preferences.data(forKey: "DStarListeningSelections"), data.count <= 65_536,
           let saved = try? JSONDecoder().decode([DStarListeningSelection].self, from: data) {
            var ids: Set<UUID> = []
            selections = Array(saved.filter { $0.valid && ids.insert($0.id).inserted }.prefix(100))
        }
    }

    func perform(_ command: DStarReceiveCommand, portID: String, audioOwner: UUID? = nil,
                 updated: @escaping @MainActor () -> Void = {}) {
        guard !busy else { return }
        let expected = self.portID == portID ? snapshot : nil
        guard !command.changesRadio || expected != nil else {
            failed = true; status = "Read Radio before applying receive controls."; return
        }
        let lease = UUID()
        let ownsLease: Bool
        if let audioOwner, let use = KenwoodUseMonitor.shared.use(for: portID), use.id == audioOwner, use.owner == .dstar {
            ownsLease = false
        } else {
            guard KenwoodUseMonitor.shared.begin(id: lease, portID: portID, owner: .dstar, stop: { [weak self] in self?.cancel() }) else {
                failed = true; status = KenwoodUseMonitor.shared.startBlocker(for: portID) ?? "The Kenwood is unavailable."; return
            }
            ownsLease = true
        }
        busy = true; failed = false
        status = command.changesRadio ? "Applying and verifying receive settings…" : "Reading radio; no settings will be changed…"
        let discover = discover, connect = connect
        let worker = Task.detached(priority: .utility) {
            guard let port = discover().first(where: { $0.id == portID && $0.supportsKenwoodSetup }) else {
                throw KenwoodControlError.message("The selected TH-D74 is not connected.")
            }
            try Task.checkCancellation()
            return try await KenwoodControlSession(transport: connect(port)).dstarReceive(command, expected: expected)
        }
        self.worker = worker
        task = Task { [self] in
            defer {
                self.worker = nil; task = nil; busy = false
                if ownsLease { KenwoodUseMonitor.shared.end(lease) }
                updated()
            }
            do {
                let result = try await worker.value
                snapshot = result; self.portID = portID
                KenwoodBandMonitor.shared.record(result, for: portID)
                KenwoodBatteryMonitor.shared.record(result.battery, for: portID)
                status = command.changesRadio ? "Receive settings verified. These changes stay on the radio after Stop." : "Radio read. DV/DR and frequency below are last-read settings."
            } catch {
                snapshot = nil
                if command.changesRadio { KenwoodBandMonitor.shared.invalidate(portID) }
                failed = !(error is CancellationError)
                status = error is CancellationError ? "Control operation cancelled; serial cleanup finished." : error.localizedDescription
                SkywaveLog.failure(.receiver, "D-STAR receive-control operation ended.", error)
            }
        }
    }

    func save(name: String, band: KenwoodBand) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !name.isEmpty, name.count <= 60, selections.count < 100,
              let value = snapshot?.bands[band], value.modulation == DStarMode.dv.rawValue,
              value.memoryMode == 0, let frequency = value.frequency else {
            failed = true; status = "Read or tune a DV VFO first, then give the selection a name (up to 60 characters; 100 selections maximum)."; return
        }
        let selection = DStarListeningSelection(id: UUID(), name: name, band: band, frequency: frequency)
        guard selection.valid else { return }
        selections.append(selection)
        persist()
        failed = false
        status = "Saved DV listening selection on this Mac. Loading it only fills the draft; Tune DV applies it."
    }
    func remove(_ id: UUID) { selections.removeAll { $0.id == id }; persist() }
    private func persist() {
        if let data = try? JSONEncoder().encode(selections) { preferences.set(data, forKey: "DStarListeningSelections") }
    }
    func cancel() { worker?.cancel() }
    func cancelAndWait() async { cancel(); await task?.value }
}
