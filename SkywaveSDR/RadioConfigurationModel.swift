import Combine
import Foundation

@MainActor
final class RadioConfigurationModel: ObservableObject {
    let port: SerialPacketPort
    @Published private(set) var configurations: [RadioConfiguration] = []
    @Published var selectedID: UUID? { didSet { if oldValue != selectedID { preview = nil; changes = []; lastResult = nil; if let selected { name = selected.name; lastResult = try? storage().lastResult(selected.id) } } } }
    @Published var name = "Before Skywave experiments"
    @Published private(set) var preview: KenwoodSettings?
    @Published private(set) var changes: [String] = []
    @Published private(set) var status = "Save a fresh snapshot before experimenting, or select a saved configuration to preview restoration."
    @Published private(set) var lastResult: String?
    @Published private(set) var busy = false
    @Published private(set) var failed = false
    private var store: RadioConfigurationStore?
    private var worker: Task<KenwoodSettings, Error>?
    private let discover: @Sendable () -> [SerialPacketPort]
    private let connect: @Sendable (SerialPacketPort) throws -> any SerialPacketTransport
    var selected: RadioConfiguration? { configurations.first { $0.id == selectedID } }

    init(port: SerialPacketPort, store: RadioConfigurationStore? = nil,
         discover: @escaping @Sendable () -> [SerialPacketPort] = { SerialPacketPort.discover() },
         connect: @escaping @Sendable (SerialPacketPort) throws -> any SerialPacketTransport = { try SerialPacketConnection(port: $0, baud: 9600, allowWrites: true) }) {
        self.port = port; self.store = store; self.discover = discover; self.connect = connect
        refresh()
    }
    deinit { worker?.cancel() }
    func cancel() { worker?.cancel() }
    private func storage() throws -> RadioConfigurationStore {
        if let store { return store }
        let result = try RadioConfigurationStore(url: RadioConfigurationStore.defaultURL()); store = result; return result
    }
    func refresh() {
        do { configurations = try storage().list(); lastResult = try selected.flatMap { try storage().lastResult($0.id) } }
        catch { fail(error) }
    }
    private func fail(_ error: Error) { failed = true; status = error.localizedDescription }
    var restoreProblem: String? {
        guard let selected else { return "Select a saved configuration." }
        guard selected.radioID == port.id else { return "This snapshot belongs to a different USB device identity. Importing does not authorize writing it to another radio." }
        return selected.settings.configurationProblem
    }
    private func perform(_ operation: @escaping @Sendable (KenwoodControlSession) async throws -> KenwoodSettings) async -> KenwoodSettings? {
        guard !busy else { return nil }
        let use = UUID()
        guard KenwoodUseMonitor.shared.begin(id: use, portID: port.id, owner: .setup, stop: { [weak self] in self?.cancel() }) else {
            status = KenwoodUseMonitor.shared.startBlocker(for: port.id) ?? "The radio is busy."; failed = true; return nil
        }
        busy = true; failed = false
        let discover = discover, connect = connect, port = port
        let task = Task.detached(priority: .utility) {
            guard let current = discover().first(where: { $0.id == port.id }), current.supportsKenwoodSetup else { throw SerialPacketError.unavailable }
            return try await operation(KenwoodControlSession(transport: connect(current)))
        }
        worker = task
        defer { worker = nil; busy = false; KenwoodUseMonitor.shared.end(use) }
        do {
            let settings = try await task.value
            KenwoodBandMonitor.shared.record(settings, for: port.id)
            KenwoodBatteryMonitor.shared.record(settings.battery, for: port.id)
            return settings
        } catch { KenwoodBandMonitor.shared.invalidate(port.id); preview = nil; fail(error); return nil }
    }
    func capture() async {
        guard !busy else { return }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf8.count <= 160 else { status = "Use a name of 1–160 UTF-8 bytes."; failed = true; return }
        status = "Reading fresh settings from both bands…"
        guard let value = await perform({ try await $0.run() }) else { return }
        do {
            let snapshot = RadioConfiguration(name: title, radioID: port.id, settings: value)
            try storage().save(snapshot); refresh(); selectedID = snapshot.id
            status = value.configurationProblem.map { "Saved with limited coverage. \($0)" } ?? "Current setup saved. No tuning, power, or packet data was written."
        } catch { fail(error) }
    }
    func prepareRestore() async {
        guard !busy, let selected else { return }
        if let issue = restoreProblem { status = issue; failed = true; return }
        status = "Reading current settings for the restore preview…"
        preview = nil; changes = []
        guard let current = await perform({ try await $0.run() }) else { return }
        guard current.model == selected.settings.model, current.firmware == selected.settings.firmware else {
            status = "Model or firmware differs from this snapshot. Restoration is unavailable."; failed = true; return
        }
        if let issue = current.configurationProblem { status = issue; failed = true; return }
        preview = current; changes = selected.settings.configurationChanges(from: current)
        lastResult = try? storage().lastResult(selected.id)
        status = changes.isEmpty ? "The reported operating settings already match this snapshot." : "Review changes. A fresh recovery snapshot will be saved before writing."
    }
    func restore() async {
        guard !busy, let selected, let preview, restoreProblem == nil, !changes.isEmpty else { return }
        let database: RadioConfigurationStore
        do { database = try storage() } catch { fail(error); return }
        status = "Saving recovery, restoring both bands, and verifying read-back…"
        let result = await perform { session in
            try await session.restoreConfiguration(selected.settings, expected: preview) { current in
                try database.save(RadioConfiguration(name: "Recovery before restoring \(selected.name)", radioID: selected.radioID, settings: current, recovery: true))
            }
        }
        let message: String
        if let result {
            message = "Restored and verified · \(Date().formatted(date: .abbreviated, time: .standard))"
            self.preview = nil; changes = []
            KenwoodBandMonitor.shared.markConfiguration(selected.name, settings: result, for: port.id)
        } else { message = "Restore failed · \(Date().formatted(date: .abbreviated, time: .standard)): \(status)" }
        do { try database.recordResult(selected.id, message: message); refresh(); lastResult = message; if result != nil { status = message } }
        catch { status = "\(message). Restore history could not be saved: \(error.localizedDescription)"; failed = true }
    }
    func rename() {
        guard !busy, var selected else { return }
        do { selected.name = name.trimmingCharacters(in: .whitespacesAndNewlines); try storage().save(selected); refresh(); status = "Configuration renamed."; failed = false }
        catch { fail(error) }
    }
    func delete() {
        guard !busy, let selected else { return }
        do { try storage().delete(selected.id); selectedID = nil; refresh(); status = "Saved configuration deleted; the radio was not changed."; failed = false }
        catch { fail(error) }
    }
    func importConfiguration(_ data: Data) {
        guard !busy else { return }
        do {
            let value = try RadioConfiguration.decode(data)
            guard !configurations.contains(where: { $0.id == value.id }) else { throw KenwoodControlError.message("This snapshot is already in the library.") }
            try storage().save(value); refresh(); selectedID = value.id; status = "Configuration imported. The radio was not changed."; failed = false
        } catch { fail(error) }
    }
}
