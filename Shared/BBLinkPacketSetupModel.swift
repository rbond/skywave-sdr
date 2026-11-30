import Combine
import Foundation

@MainActor final class BBLinkPacketSetupModel: ObservableObject {
    @Published private(set) var busy = false
    @Published private(set) var status = "Read the radio before reviewing packet changes. Reading briefly pauses reception and resumes KISS; it sends no RF packet."
    @Published private(set) var preview: PacketRadioSetupPreview?
    @Published private(set) var presets: [PacketRadioPreset] = []
    @Published private(set) var needsManualRecovery: Bool
    @Published private(set) var recovery: PacketRadioRecovery?
    private weak var session: BBLinkAPRSSession?
    private let preferences: UserDefaults
    private let now: () -> Date
    private var generation = UUID()

    init(session: BBLinkAPRSSession, preferences: UserDefaults, now: @escaping () -> Date) {
        self.session = session; self.preferences = preferences; self.now = now
        needsManualRecovery = preferences.bool(forKey: "bbLinkSetupInterrupted")
        if let data = preferences.data(forKey: "bbLinkPacketPresets"), data.count <= 32_768,
           let saved = try? JSONDecoder().decode([PacketRadioPreset].self, from: data), saved.count <= 16,
           saved.allSatisfy(\.valid), Set(saved.map(\.id)).count == saved.count { presets = saved }
        if let data = preferences.data(forKey: "bbLinkPacketRecovery"), data.count <= 16_384,
           let saved = try? JSONDecoder().decode(PacketRadioRecovery.self, from: data), saved.settings.valid { recovery = saved }
    }
    func cancelPreview() { preview = nil }
    func connectionEnded() {
        generation = UUID(); preview = nil
        if busy { status = "Setup was interrupted. Check KISS and the saved recovery settings on the handheld." }
        busy = false
    }
    func acknowledgeManualRecovery() {
        guard !busy else { return }
        preferences.set(false, forKey: "bbLinkSetupInterrupted"); needsManualRecovery = false
        status = "Handheld recovery acknowledged. Read again for verified settings; reception alone does not verify tuning."
    }
    func save(_ preset: PacketRadioPreset) {
        guard !busy, preset.valid else { status = "Use a name up to 80 bytes and valid packet settings."; return }
        var updated = presets
        if let index = updated.firstIndex(where: { $0.id == preset.id }) { updated[index] = preset }
        else {
            guard updated.count < 16 else { status = "Keep at most sixteen packet presets."; return }
            updated.append(preset)
        }
        do { preferences.set(try JSONEncoder().encode(updated), forKey: "bbLinkPacketPresets"); presets = updated; status = "Preset saved on this device. The radio was not changed." }
        catch { status = error.localizedDescription }
    }
    func delete(_ id: UUID) {
        guard !busy else { return }
        let updated = presets.filter { $0.id != id }
        do { preferences.set(try JSONEncoder().encode(updated), forKey: "bbLinkPacketPresets"); presets = updated }
        catch { status = error.localizedDescription }
    }
    func read() async { await perform(preset: nil, applying: nil) }
    func review(_ preset: PacketRadioPreset) async {
        guard preset.valid else { status = "Enter valid named packet settings."; return }
        await perform(preset: preset, applying: nil)
    }
    func applyReviewed() async {
        guard let approved = preview else { return }
        preview = nil
        guard approved.connection == session?.activitySessionID, approved.expiresAt > now() else {
            status = "The review expired or the connection changed. Review again."; return
        }
        await perform(preset: approved.preset, applying: approved)
    }

    private func perform(preset: PacketRadioPreset?, applying approved: PacketRadioSetupPreview?) async {
        guard !busy, let session else { return }
        preview = nil
        let connection = session.activitySessionID, token = UUID()
        let control: BBLinkRadioControl
        do { control = try session.beginPacketSetup() }
        catch { status = error.localizedDescription; return }
        generation = token; busy = true
        preferences.set(true, forKey: "bbLinkSetupInterrupted"); needsManualRecovery = true
        status = approved == nil ? "Pausing KISS and reading the connected radio…" : "Reading again before applying the reviewed packet settings…"
        var baseline: PacketRadioSettings?
        var restoreBand: Int?
        var wroteSettings = false
        do {
            restoreBand = try await control.pauseKISS()
            let current = try await control.readSettings(); baseline = current
            var result = current
            if let approved, let preset {
                guard current.sameOperatingSettings(as: approved.baseline) else {
                    throw APRSOperationError.invalid("The radio changed after review. Read the new settings and review again; no tuning changes were written.")
                }
                _ = try preset.changes(from: current)
                let saved = PacketRadioRecovery(settings: current, preset: preset, savedAt: now())
                preferences.set(try JSONEncoder().encode(saved), forKey: "bbLinkPacketRecovery"); recovery = saved
                status = "Recovery saved. Applying packet settings and checking read-back…"
                wroteSettings = true
                result = try await control.apply(preset, baseline: current)
            }
            let proposedChanges = preset != nil && approved == nil ? try preset!.changes(from: result) : []
            try await control.resumeKISS(band: result.band)
            guard generation == token, session.activitySessionID == connection else { return }
            session.completePacketSetup(settings: result, retuned: wroteSettings)
            preferences.set(false, forKey: "bbLinkSetupInterrupted"); needsManualRecovery = false; busy = false
            if let preset, approved == nil, session.foreground {
                let changes = proposedChanges
                preview = PacketRadioSetupPreview(connection: session.activitySessionID, baseline: result, preset: preset,
                    changes: changes, expiresAt: now().addingTimeInterval(60))
                status = changes.isEmpty ? "The last-read packet settings already match this preset." : "Review these changes. Apply reads again, saves recovery and verifies the result."
            } else {
                status = wroteSettings ? "Packet setup verified; KISS reception resumed with beacons off." : "Settings read; KISS reception resumed. Beacons remain off until explicitly enabled."
            }
        } catch {
            let failure = error.localizedDescription
            guard generation == token, session.activitySessionID == connection else { return }
            session.recordDiagnosticSettingsFailure(command: control.diagnosticCommand.flatMap(DiagnosticControlCommand.init(rawValue:)))
            do {
                if wroteSettings, let baseline, let preset { try await control.restore(baseline, changedBand: preset.band) }
                else if let restoreBand { try await control.recoverKISS(band: restoreBand) }
                else { throw APRSOperationError.invalid("The original data band could not be read.") }
                guard generation == token, session.activitySessionID == connection else { return }
                session.completePacketSetup(settings: baseline, retuned: false)
                preferences.set(false, forKey: "bbLinkSetupInterrupted"); needsManualRecovery = false; busy = false
                status = "\(failure) \(wroteSettings ? "Starting packet settings restored and verified." : "KISS reception restored.")"
            } catch {
                guard generation == token, session.activitySessionID == connection else { return }
                busy = false
                status = "\(failure) Recovery could not be verified: \(error.localizedDescription) Check the saved recovery values and restore KISS on the handheld before sending a beacon."
                session.stop(reason: "Packet setup interrupted. Check KISS mode on the handheld; no RF packet was sent by setup.")
            }
        }
    }
}
