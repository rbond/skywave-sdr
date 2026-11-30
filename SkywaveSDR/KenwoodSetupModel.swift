import Combine
import Foundation

@MainActor
final class KenwoodSetupModel: ObservableObject {
    @Published private(set) var settings: KenwoodSettings?
    @Published var draft = KenwoodSetupDraft()
    @Published private(set) var isBusy = false
    @Published private(set) var status = "Read the connected radio before editing settings."
    @Published private(set) var failed = false
    @Published private(set) var blockedByOwnership = false
    @Published private(set) var guidedMode: KenwoodTNCMode?
    private var worker: Task<KenwoodSettings, Error>?
    private let recovery: @Sendable (KenwoodSettings, String) throws -> Void
    private let discover: @Sendable () -> [SerialPacketPort]
    private let connect: @Sendable (SerialPacketPort, Int) throws -> any SerialPacketTransport

    init(discover: @escaping @Sendable () -> [SerialPacketPort] = { SerialPacketPort.discover() },
         connect: @escaping @Sendable (SerialPacketPort, Int) throws -> any SerialPacketTransport = { try SerialPacketConnection(port: $0, baud: $1, allowWrites: true) },
         recovery: @escaping @Sendable (KenwoodSettings, String) throws -> Void = { try RadioConfigurationStore.saveRecovery($0, radioID: $1) }) {
        self.discover = discover; self.connect = connect; self.recovery = recovery
    }

    deinit { worker?.cancel() }
    func cancel() { worker?.cancel() }
    func reset() {
        guard !isBusy else { return }
        settings = nil; failed = false; blockedByOwnership = false; draft = KenwoodSetupDraft(); guidedMode = nil
        status = "Read the connected radio before editing settings."
    }

    func selectBand(_ band: KenwoodBand) {
        draft.band = band
        draft.allowVFOTransition = guidedMode != nil
        draft.frequencyMHz = guidedMode == nil ? settings?.bands[band]?.frequency.map(KenwoodSetupDraft.mhz) ?? "" : "144.390000"
        draft.squelch = settings?.bands[band]?.squelch
    }

    func prepare(for mode: KenwoodTNCMode) {
        guard !isBusy, let settings, mode != .off else { return }
        guidedMode = mode
        draft = settings.draft()
        draft.mode = mode
        draft.speed = .baud1200
        draft.frequencyMHz = "144.390000"
        draft.allowVFOTransition = true
    }

    func useManualSetup() { guidedMode = nil; draft.allowVFOTransition = false }

    func statusForDisplay(ownershipBlocker: String?) -> String {
        guard blockedByOwnership else { return status }
        return ownershipBlocker ?? "Kenwood controls are available. Read settings again to refresh the radio configuration."
    }

    var changes: [String] {
        guard let settings else { return [] }
        return (try? draft.changes(from: settings)) ?? []
    }
    var problem: String? {
        guard let settings else { return nil }
        if guidedMode != nil {
            guard settings.speed != nil, settings.bands[draft.band]?.frequency != nil,
                  settings.bands[draft.band]?.memoryMode != nil, settings.bands[draft.band]?.modulation != nil else {
                return "The radio did not report all settings needed for guided configuration. Read again, or use Adjust Manually for the supported controls."
            }
            if guidedMode == .kiss, settings.mode == .kiss, !settings.kissOnUSB {
                return "Set Menu 983 (KISS TNC) to USB on the handheld, then read the settings again."
            }
        }
        do { _ = try draft.changes(from: settings); return nil }
        catch { return error.localizedDescription }
    }

    func execute(portID: String, baud: Int, apply: Bool) async -> KenwoodSettings? {
        guard !isBusy else { return nil }
        blockedByOwnership = false
        guard !apply || settings != nil else {
            failed = true; status = "Read Current Settings before applying changes."
            return nil
        }
        if apply, let problem {
            failed = true; status = problem
            return nil
        }
        let useID = UUID()
        guard KenwoodUseMonitor.shared.begin(id: useID, portID: portID, owner: .setup,
                                              stop: { [weak self] in self?.cancel() }) else {
            blockedByOwnership = true
            status = KenwoodUseMonitor.shared.startBlocker(for: portID) ?? "The Kenwood is unavailable."
            return nil
        }
        isBusy = true; failed = false
        RadioDiagnosticEvents.shared.record(.settingsStarted, for: .kenwoodUSB)
        if !apply { guidedMode = nil }
        status = apply ? "Applying settings and checking the radio’s read-back…" : "Reading radio settings; KISS may pause briefly…"
        let discover = discover, connect = connect, proposed = apply ? draft : nil
        let expected = apply ? settings : nil
        let recovery = recovery
        let task = Task.detached(priority: .utility) {
            guard let port = discover().first(where: { $0.id == portID }), port.supportsKenwoodSetup else {
                throw KenwoodControlError.message("The selected TH-D74 USB interface is not connected. Refresh the serial ports and select it again.")
            }
            let transport = try connect(port, baud)
            return try await KenwoodControlSession(transport: transport).run(apply: proposed, expected: expected, beforeApply: { try recovery($0, portID) })
        }
        worker = task
        defer { isBusy = false; worker = nil; KenwoodUseMonitor.shared.end(useID) }
        do {
            let result = try await task.value
            settings = result; draft = result.draft()
            KenwoodBatteryMonitor.shared.record(result.battery, for: portID)
            KenwoodBandMonitor.shared.record(result, for: portID)
            RadioDiagnosticEvents.shared.record(.settingsSucceeded, for: .kenwoodUSB)
            status = apply ? "Settings applied and verified. Skywave transmission remains disabled."
                           : "Settings read\(result.mode == .kiss && result.kissOnUSB ? "; KISS restored on USB" : "")."
            if result.mode == .kiss && !result.kissOnUSB {
                status += " KISS is routed to another interface; set Menu 983 to USB on the handheld."
            }
            SkywaveLog.event(.receiver, apply ? "Kenwood setup applied and verified." : "Kenwood setup read completed.")
            return result
        } catch {
            RadioDiagnosticEvents.shared.record(.settingsFailed, for: .kenwoodUSB)
            KenwoodBandMonitor.shared.invalidate(portID)
            settings = nil; failed = true
            status = "\(error.localizedDescription) Reception is stopped. Resolve the reported issue, then Read Current Settings to review a fresh preview."
            SkywaveLog.failure(.receiver, "Kenwood setup failed.", error)
            return nil
        }
    }
}
