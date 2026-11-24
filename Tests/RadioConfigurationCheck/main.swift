import Foundation
import SQLite3

@main @MainActor struct RadioConfigurationChecks {
    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RadioConfigurationCheck-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await roundTrip(folder)
        try await guardsAndRollback(folder)
        try await modelAndStorage(folder)
        print("PASS: radio configuration persistence, recovery, preview, verified restore and failure isolation")
        if CommandLine.arguments.contains("--live-configuration-roundtrip") { try await liveRoundTrip() }
    }
    static func liveRoundTrip() async throws {
        guard let port = SerialPacketPort.discover().first(where: \.supportsKenwoodSetup) else { throw SerialPacketError.unavailable }
        func session() throws -> KenwoodControlSession {
            KenwoodControlSession(transport: try SerialPacketConnection(port: port, baud: 9600, allowWrites: true))
        }
        let original = try await session().run()
        if let problem = original.configurationProblem { throw KenwoodControlError.message(problem) }
        let database = try RadioConfigurationStore(url: URL(fileURLWithPath: ".build/priority2-hardware-configurations.sqlite"))
        let baseline = RadioConfiguration(name: "Before Priority 2 live power/restore check", radioID: port.id, settings: original)
        try database.save(baseline)
        try baseline.encoded().write(to: URL(fileURLWithPath: ".build/priority2-hardware-baseline.json"), options: .atomic)
        var draft = original.draft(); draft.powers[.b] = original.bands[.b]?.power == .economicLow ? .low : .economicLow
        do {
            let changed = try await session().run(apply: draft, expected: original, beforeApply: { value in
                try database.save(RadioConfiguration(name: "Recovery before live power edit", radioID: port.id, settings: value, recovery: true))
            })
            precondition(changed.bands[.b]?.power == draft.powers[.b])
            let verified = try await session().restoreConfiguration(original, expected: changed) { value in
                try database.save(RadioConfiguration(name: "Recovery before live restore", radioID: port.id, settings: value, recovery: true))
            }
            precondition(verified == original)
            let final = try await session().run()
            guard final == original else { throw KenwoodControlError.message("Final physical read differs from the original snapshot.") }
            try database.recordResult(baseline.id, message: "Live restore verified")
            print("LIVE PASS: Band B power changed and verified, then both bands, underlying VFOs, Call/VFO selection, power, USB routing and original KISS state restored and reread. No PTT or packet data sent.")
        } catch {
            // Best-effort original power recovery if a later full restore fails.
            if let current = try? await session().run() {
                var recovery = current.draft(); recovery.powers = original.bands.compactMapValues(\.power)
                _ = try? await session().run(apply: recovery, expected: current)
            }
            throw error
        }
    }

    static func memoryRadio() -> TestKenwoodTransport {
        let radio = TestKenwoodTransport()
        radio.memories[0] = 1; radio.frequencies[0] = 146_520_000; radio.memoryChannels[0] = 12
        radio.vfoFrequencies[0] = 145_000_000; radio.vfoModulations[0] = 0
        return radio
    }
    static func roundTrip(_ folder: URL) async throws {
        let radio = memoryRadio()
        let saved = try await radio.session().run()
        precondition(saved.configurationProblem == nil && saved.bands[.a]?.memoryChannel == 12)
        precondition(saved.bands[.a]?.vfoFrequency == 145_000_000)
        _ = try await radio.session().run(apply: { var draft = saved.draft(); draft.band = .b; draft.frequencyMHz = "145.025"; draft.powers = [.a: .economicLow, .b: .low]; return draft }())
        let current = try await radio.session().run()
        let store = try RadioConfigurationStore(url: folder.appendingPathComponent("roundtrip.sqlite"))
        let result = try await radio.session().restoreConfiguration(saved, expected: current) { value in
            try store.save(RadioConfiguration(name: "Recovery", radioID: "qa", settings: value, recovery: true))
        }
        precondition(result == saved && radio.memories[0] == 1 && radio.memoryChannels[0] == 12)
        precondition(radio.frequencies[0] == 146_520_000 && radio.vfoFrequencies[0] == 145_000_000)
        precondition(radio.frequencies[1] == 433_000_000 && radio.powers == [0: 2, 1: 0])
        let recoveries = try store.list(); precondition(recoveries.count == 1 && recoveries[0].settings == current)
        precondition(!radio.commands.contains { $0.hasPrefix("TX") || $0.hasPrefix("ME ") })
        print("PASS: both-band memory/VFO/underlying VFO/power restoration with saved recovery and no channel programming")
    }
    static func guardsAndRollback(_ folder: URL) async throws {
        let radio = TestKenwoodTransport()
        let target = try await radio.session().run()
        var draft = target.draft(); draft.powers = [.a: .economicLow, .b: .low]
        _ = try await radio.session().run(apply: draft)
        let current = try await radio.session().run()
        let before = radio.commands.count
        do {
            _ = try await radio.session().restoreConfiguration(target, expected: current) { _ in throw KenwoodControlError.message("Recovery save failed") }
            preconditionFailure("Restore ignored failed recovery save")
        } catch {}
        precondition(radio.powers == [0: 3, 1: 2])
        precondition(!radio.commands.dropFirst(before).contains { $0.contains(",") && ($0.hasPrefix("PC ") || $0.hasPrefix("FQ ")) })
        radio.ignoreNextSet = "PC"
        do { _ = try await radio.session().restoreConfiguration(target, expected: current) { _ in }; preconditionFailure("Failed power verification accepted") } catch {}
        let rolledBack = try await radio.session().run(); precondition(rolledBack == current)
        radio.powers[0] = 1
        do { _ = try await radio.session().restoreConfiguration(target, expected: current) { _ in preconditionFailure("Stale preview authorized a save/write") }; preconditionFailure() } catch {}
        precondition(radio.powers[0] == 1)
        let unsupported = memoryRadio(); unsupported.unsupported = ["FO 0"]
        let partial = try await unsupported.session().run()
        precondition(partial.configurationProblem != nil && partial.bands[.a]?.vfoFrequency == nil)
        let changedMemory = memoryRadio()
        let memoryTarget = try await changedMemory.session().run()
        changedMemory.memories[0] = 0; changedMemory.frequencies[0] = 145_000_000
        changedMemory.memoryFrequencies[0] = 147_000_000; changedMemory.channelFrequencies[12] = 147_000_000
        let memoryCurrent = try await changedMemory.session().run()
        do { _ = try await changedMemory.session().restoreConfiguration(memoryTarget, expected: memoryCurrent) { _ in }; preconditionFailure("Edited memory contents were accepted") }
        catch { precondition(error.localizedDescription.contains("channel") || error.localizedDescription.contains("restored")) }
        precondition(changedMemory.channelFrequencies[12] == 147_000_000)
        let cancelled = TestKenwoodTransport()
        let cancelTarget = try await cancelled.session().run()
        cancelled.powers[0] = 3
        let cancelCurrent = try await cancelled.session().run()
        cancelled.stall = ["PC 0,2"]
        let cancellation = Task.detached { try await cancelled.session().restoreConfiguration(cancelTarget, expected: cancelCurrent) { _ in } }
        for _ in 0..<300 {
            if cancelled.lock.withLock({ cancelled.commands.contains("PC 0,2") }) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        cancellation.cancel()
        do { _ = try await cancellation.value; preconditionFailure("Cancelled restore completed") } catch {}
        cancelled.stall = []
        let afterCancellation = try await cancelled.session().run()
        precondition(afterCancellation == cancelCurrent, "Cancellation failed to restore the pre-write baseline")
        print("PASS: failed recovery save, power mismatch rollback, stale-preview rejection, incomplete coverage and edited memory detection")
    }
    static func modelAndStorage(_ folder: URL) async throws {
        let url = folder.appendingPathComponent("library.sqlite"), radio = memoryRadio()
        let port = SerialPacketPort(id: "configuration-qa", name: "TH-D74 QA", path: "/dev/qa", isKenwood: true)
        let store = try RadioConfigurationStore(url: url)
        let model = RadioConfigurationModel(port: port, store: store, discover: { [port] }, connect: { _ in radio })
        await model.capture()
        precondition(!model.failed && model.configurations.count == 1 && model.selected?.settings.bands[.a]?.memoryChannel == 12)
        let value = model.selected!, data = try value.encoded()
        let decoded = try RadioConfiguration.decode(data); precondition(value == decoded)
        let reopened = try RadioConfigurationStore(url: url); let records = try reopened.list(); precondition(records == [value])
        model.name = "My saved setup"; model.rename(); precondition(model.selected?.name == "My saved setup")
        let count = radio.commands.count
        let use = UUID(); KenwoodUseMonitor.shared.begin(id: use, portID: port.id, owner: .kiss)
        await model.prepareRestore(); precondition(radio.commands.count == count && model.failed)
        KenwoodUseMonitor.shared.end(use)
        await model.prepareRestore(); precondition(model.preview != nil && model.changes.isEmpty)
        radio.powers[0] = 3
        await model.prepareRestore(); precondition(!model.changes.isEmpty)
        await model.restore()
        precondition(!model.failed && model.lastResult?.hasPrefix("Restored and verified") == true)
        precondition(model.configurations.contains { $0.recovery } && radio.powers[0] == 2)
        let history = try reopened.lastResult(value.id); precondition(history?.contains("verified") == true)
        precondition(KenwoodBandMonitor.shared.configurationStatus(for: port.id)?.contains("bands match") == true)
        model.importConfiguration(data); precondition(model.failed && model.status.contains("already"))
        var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        object["version"] = 999
        let unsupported = try JSONSerialization.data(withJSONObject: object)
        do { _ = try RadioConfiguration.decode(unsupported); preconditionFailure() } catch {}
        do { _ = try RadioConfiguration.decode(Data(repeating: 0, count: 65_537)); preconditionFailure() } catch {}
        let other = SerialPacketPort(id: "different", name: "Other", path: "/dev/other", isKenwood: true)
        let different = RadioConfigurationModel(port: other, store: store, discover: { [other] }, connect: { _ in preconditionFailure("Foreign snapshot opened USB") })
        different.selectedID = value.id; precondition(different.restoreProblem != nil)
        let powerModel = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in radio }, recovery: { settings, id in
            try store.save(RadioConfiguration(name: "Before power edit", radioID: id, settings: settings, recovery: true))
        })
        _ = await powerModel.execute(portID: port.id, baud: 9600, apply: false)
        powerModel.draft.powers[.a] = .economicLow
        _ = await powerModel.execute(portID: port.id, baud: 9600, apply: true)
        let baseline = try store.list(); precondition(baseline.contains { $0.name == "Before power edit" })
        model.delete(); precondition(!model.configurations.contains { $0.id == value.id })
        let failingPower = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in radio }, recovery: { _, _ in throw KenwoodControlError.message("Disk save failed") })
        _ = await failingPower.execute(portID: port.id, baud: 9600, apply: false)
        let oldPower = radio.powers
        failingPower.draft.powers[.b] = .economicLow
        let denied = await failingPower.execute(portID: port.id, baud: 9600, apply: true)
        precondition(denied == nil && failingPower.failed && radio.powers == oldPower)
        let corruptURL = folder.appendingPathComponent("corrupt.sqlite")
        let corruptStore = try RadioConfigurationStore(url: corruptURL); try corruptStore.save(value)
        var handle: OpaquePointer?; precondition(sqlite3_open(corruptURL.path, &handle) == SQLITE_OK)
        precondition(sqlite3_exec(handle, "UPDATE configurations SET checksum='wrong'", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)
        do { _ = try corruptStore.list(); preconditionFailure("Corrupt snapshot accepted") } catch {}
        print("PASS: SQLite reopen/rename/delete/history, JSON round trip/limits/version, device binding, busy ownership, power baselines and applied status")
    }
}
