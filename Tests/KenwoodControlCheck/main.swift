import Darwin
import Foundation

private final class SourceRecovery: @unchecked Sendable {
    private let lock = NSLock()
    private var value: KenwoodSettings?
    var snapshot: KenwoodSettings? { lock.withLock { value } }
    func save(_ settings: KenwoodSettings) { lock.withLock { value = settings } }
}

@main struct KenwoodChecks {
    static func main() async throws {
        if CommandLine.arguments.contains("--live-kiss-read-only") {
            do { try await liveKISSRead() }
            catch { print("LIVE KISS READ FAILED:", error.localizedDescription); exit(1) }
            return
        }
        checkFramer()
        try checkDrafts()
        try await checkQueries()
        try await checkBandStatus()
        try await checkKISSTransitions()
        try await checkApply()
        try await checkSquelch()
        try await checkFailures()
        try await checkCancellation()
        try await checkModel()
        try await checkGuidedConfiguration()
        try await checkGuidedPacketBand()
        try await checkSingleBandPacketSetup()
        try await checkGuidedSourceTransition()
        if CommandLine.arguments.contains("--live-read") {
            do { try await liveRead() }
            catch { print("LIVE READ FAILED:", error.localizedDescription); exit(1) }
        }
        if CommandLine.arguments.contains("--live-band-read") {
            do { try await liveRead(allowKISSExit: true) }
            catch { print("LIVE BAND READ FAILED:", error.localizedDescription); exit(1) }
        }
        if CommandLine.arguments.contains("--live-kiss-read") {
            do { try await liveKISSRead() }
            catch { print("LIVE KISS READ FAILED:", error.localizedDescription); exit(1) }
        }
    }

    static func checkFramer() {
        var framer = KenwoodReplyFramer()
        let noise: [UInt8] = [0xC0, 0] + Array("ID TH-D74\rTN 1,0\r".utf8) + [0xC0]
        let bytes = noise + Array("ID TH-D74\rFV 1.11\r".utf8)
        var replies: [String] = []
        for byte in bytes { replies += framer.append([byte]) }
        precondition(replies == ["ID TH-D74", "FV 1.11"], "RF payload was mistaken for a PC reply")
        precondition(framer.append(Array((String(repeating: "x", count: 2_000) + "\rTN 0,1\r").utf8)) == ["TN 0,1"])
        print("PASS: fragmented PC replies, binary KISS isolation, bounded line buffers and recovery")
    }

    static func checkDrafts() throws {
        for (text, expected) in [("144.39", UInt32(144_390_000)), ("0.1", 100_000), ("524.000000", 524_000_000)] {
            var draft = KenwoodSetupDraft(); draft.frequencyMHz = text
            let result = try draft.frequency(); precondition(result == expected)
        }
        for text in ["", "144.39\rTX", "-144.39", "144.1234567", "524.000001", "1e8", "4294967296"] {
            var draft = KenwoodSetupDraft(); draft.frequencyMHz = text
            do { _ = try draft.frequency(); preconditionFailure("Invalid frequency accepted") } catch {}
        }
        print("PASS: frequency bounds and command-injection rejection")
    }

    static func checkQueries() async throws {
        for initial in [0, 1, 2] {
            let radio = TestKenwoodTransport(); radio.mode = initial; radio.band = 1; radio.beacon = 3
            let snapshot = try await radio.session().run()
            precondition(snapshot.mode.rawValue == initial && snapshot.band == .b && snapshot.firmware == "1.11")
            precondition(snapshot.bands[.a]?.frequency == 144_390_000 && snapshot.bands[.b]?.frequency == 433_000_000)
            precondition(radio.mode == initial && radio.band == 1 && radio.beacon == 3 && radio.closed)
            precondition(!radio.commands.contains(where: { $0.hasPrefix("FQ 0,") || $0.hasPrefix("FQ 1,") || $0.hasPrefix("PT ") || $0.hasPrefix("AS ") }))
        }
        let readOnly = TestKenwoodTransport(); readOnly.mode = 2
        do { _ = try await readOnly.session().run(allowKISSExit: false); preconditionFailure("Read-only check changed KISS") } catch {}
        precondition(readOnly.mode == 2 && readOnly.commands == ["ID", "ID"] && readOnly.closed)
        print("PASS: Off/APRS/KISS settings reads, original-mode restoration and strict read-only probe")
    }

    @MainActor static func checkBandStatus() async throws {
        let radio = TestKenwoodTransport()
        let initial = try await radio.session().run(allowKISSExit: false)
        precondition(initial.bands[.a]?.power == .low && initial.bands[.b]?.power == .high)
        precondition(radio.commands.contains("PC 0") && radio.commands.contains("PC 1"))
        precondition(!radio.commands.contains { $0.hasPrefix("PC 0,") || $0.hasPrefix("PC 1,") })
        var later = initial; later.readAt = .distantPast
        precondition(later == initial, "Snapshot time invalidated a settings preview")
        let monitor = KenwoodBandMonitor()
        monitor.record(initial, for: "radio-one")
        precondition(monitor.readings["radio-two"] == nil)
        let count = radio.commands.count
        _ = monitor.readings["radio-one"]
        precondition(radio.commands.count == count, "Observing cached status queried the radio")
        radio.unsupported = ["PC 0"]; radio.powers[1] = 99
        let partial = try await radio.session().run(allowKISSExit: false)
        precondition(partial.bands[.a]?.power == nil && partial.bands[.b]?.power == nil)
        monitor.record(partial, for: "radio-one")
        precondition(monitor.readings["radio-one"]?.bands[.a]?.power == nil, "Unsupported power retained a stale value")
        precondition(partial.bands[.a]?.frequency == initial.bands[.a]?.frequency && radio.closed)
        monitor.record(initial, for: "radio-two")
        monitor.invalidate("radio-one")
        precondition(monitor.readings["radio-one"] == nil && monitor.readings["radio-two"] != nil)
        print("PASS: per-band read-only power, unsupported/invalid replies, timestamp equality and isolated passive status cache")
    }

    static func checkApply() async throws {
        let radio = TestKenwoodTransport(); radio.modulations[1] = 1
        var draft = KenwoodSetupDraft(); draft.band = .b; draft.speed = .baud9600; draft.frequencyMHz = "445.01"
        let result = try await radio.session().run(apply: draft)
        precondition(result.mode == .kiss && result.band == .b && result.speed == .baud9600 && result.kissOnUSB)
        precondition(radio.mode == 2 && radio.band == 1 && radio.frequencies[1] == 445_010_000 && radio.modulations[1] == 0)
        precondition(radio.frequencies[0] == 144_390_000 && !radio.commands.contains { $0.hasPrefix("FQ 0,") || $0.hasPrefix("MD 0,") })
        precondition(radio.commands.contains("FQ 1,0445010000") && radio.commands.contains("FQ 1"))
        let aprs = TestKenwoodTransport(); aprs.mode = 2; aprs.beacon = 3
        var aprsDraft = KenwoodSetupDraft(); aprsDraft.mode = .aprs
        let active = try await aprs.session().run(apply: aprsDraft)
        precondition(active.mode == .aprs && active.beaconControl == 0 && aprs.beacon == 0)
        precondition(aprs.commands.firstIndex(of: "PT 0")! < aprs.commands.firstIndex(of: "TN 1,0")!)
        let off = TestKenwoodTransport(); off.mode = 2
        var offDraft = KenwoodSetupDraft(); offDraft.mode = .off
        _ = try await off.session().run(apply: offDraft)
        precondition(off.mode == 0)
        print("PASS: KISS mode/band/speed/frequency/FM apply, read-back, untouched other band, Off mode and manual-only APRS beacon control")
    }

    static func checkKISSTransitions() async throws {
        let rerouted = TestKenwoodTransport()
        rerouted.mode = 2; rerouted.band = 1; rerouted.kissUSBNeedsRestart = true
        let refreshed = try await rerouted.session().run()
        precondition(refreshed.mode == .kiss && refreshed.kissOnUSB && refreshed.band == .b)
        precondition(rerouted.mode == 2 && rerouted.band == 1 && rerouted.closed)
        precondition(rerouted.commands.contains("TN 0,1") && rerouted.commands.contains("TN 2,1"))
        precondition(!rerouted.commands.contains { $0.hasPrefix("FQ 0,") || $0.hasPrefix("FQ 1,") || $0.hasPrefix("AS ") || $0.hasPrefix("PT ") })
        print("PASS: a changed USB route is restarted and verified before reporting KISS unavailable; no tuning, speed or beacon writes")
        let delayed = TestKenwoodTransport()
        delayed.mode = 2; delayed.band = 1
        delayed.settleAfterExit = .milliseconds(100)
        delayed.unfinishedKISSFrame = true
        for _ in 0..<3 {
            let settings = try await delayed.session().run()
            precondition(settings.mode == .kiss && settings.kissOnUSB && settings.band == .b && delayed.mode == 2 && delayed.closed)
        }
        precondition(delayed.commands.filter { $0 == "KISS_RETURN" }.count == 3)
        precondition(!delayed.commands.contains { $0.hasPrefix("FQ 0,") || $0.hasPrefix("FQ 1,") || $0.hasPrefix("AS ") || $0.hasPrefix("PT ") })
        let busy = TestKenwoodTransport(); busy.busyReplies["ID"] = 2
        let settings = try await busy.session().run()
        precondition(settings.mode == .off && busy.mode == 0 && !busy.commands.contains("KISS_RETURN"), "Busy command mode was mistaken for KISS")
        let alwaysBusy = TestKenwoodTransport(); alwaysBusy.busyReplies["ID"] = 20
        do { _ = try await alwaysBusy.session().run(); preconditionFailure("Busy retries were unbounded") }
        catch { precondition(error.localizedDescription.contains("busy")) }
        precondition(alwaysBusy.commands == ["ID", "ID", "ID", "ID"] && alwaysBusy.closed)
        let silent = TestKenwoodTransport(); silent.stall = ["ID"]
        do { _ = try await silent.session().run(); preconditionFailure("Silent radio accepted") }
        catch {
            precondition(error.localizedDescription.contains("did not answer PC commands") && !error.localizedDescription.contains("did not identify"))
        }
        print("PASS: repeated KISS reads tolerate delayed mode changes, a lost first query and truncated old frames; busy replies retry without changing mode; silence is reported separately from an unsupported model")
    }

    static func checkSquelch() async throws {
        for band in KenwoodBand.allCases {
            for mode in [KenwoodTNCMode.aprs, .kiss] {
                let radio = TestKenwoodTransport(); radio.mode = mode.rawValue; radio.band = band.rawValue
                radio.memories[band.rawValue] = 1
                let snapshot = try await radio.session().run()
                precondition(snapshot.bands[.a]?.squelch == 2 && snapshot.bands[.b]?.squelch == 3)
                precondition(!radio.commands.contains { $0.hasPrefix("SQ 0,") || $0.hasPrefix("SQ 1,") })
                var draft = snapshot.draft(); draft.squelch = band == .a ? 0 : 5
                let result = try await radio.session().run(apply: draft, expected: snapshot)
                precondition(result.bands[band]?.squelch == draft.squelch && result.mode == mode)
                precondition(radio.squelches[band.rawValue] == draft.squelch && radio.mode == mode.rawValue && radio.closed)
                let other = band == .a ? KenwoodBand.b : .a
                precondition(radio.squelches[other.rawValue] == snapshot.bands[other]?.squelch)
                precondition(!radio.commands.contains { $0.hasPrefix("FQ \(band.rawValue),") || $0.hasPrefix("VM \(band.rawValue),") || $0.hasPrefix("SQ \(other.rawValue),") })
                let write = radio.commands.firstIndex(of: "SQ \(band.rawValue),\(draft.squelch!)")!
                precondition(radio.squelchWriteModes.last == KenwoodTNCMode.off.rawValue,
                             "Squelch changed before the TNC was off")
                precondition(radio.commands[(write + 1)...].contains("SQ \(band.rawValue)"))
            }
        }
        let stale = TestKenwoodTransport(); stale.mode = 2
        let expected = try await stale.session().run()
        var draft = expected.draft(); draft.squelch = 5
        stale.squelches[0] = 4
        do { _ = try await stale.session().run(apply: draft, expected: expected); preconditionFailure("A front-panel squelch change was overwritten") }
        catch { precondition(error.localizedDescription.contains("changed since")) }
        precondition(stale.squelches[0] == 4 && stale.mode == 2 && !stale.commands.contains("SQ 0,5"))

        for ignoreSquelch in [true, false] {
            let radio = TestKenwoodTransport(); radio.mode = 1
            let snapshot = try await radio.session().run()
            var draft = snapshot.draft(); draft.squelch = 5; draft.mode = .kiss
            if ignoreSquelch { radio.ignoreNextSet = "SQ" } else { radio.kissUSB = false }
            do { _ = try await radio.session().run(apply: draft, expected: snapshot); preconditionFailure("An unverified setup was accepted") } catch {}
            precondition(radio.squelches == [0: 2, 1: 3] && radio.mode == 1 && radio.closed,
                         "Failed squelch write or later mode transition did not restore the original squelch")
        }
        let unsupported = TestKenwoodTransport(); unsupported.unsupported = ["SQ 1"]; unsupported.squelches[0] = 9
        let partial = try await unsupported.session().run()
        precondition(partial.bands[.a]?.squelch == nil && partial.bands[.b]?.squelch == nil)
        for value in [-1, 6, 0] {
            var draft = partial.draft(); draft.squelch = value
            do { _ = try draft.changes(from: partial); preconditionFailure("Unknown or invalid squelch was accepted") } catch {}
        }
        print("PASS: per-band APRS/KISS squelch reads, verified 0/5 writes in memory mode, other-band preservation, stale-setting rejection, failure rollback and unsupported/invalid levels")
    }

    static func checkFailures() async throws {
        let radio = TestKenwoodTransport(); radio.mode = 2; radio.ignoreNextSet = "FQ"
        var draft = KenwoodSetupDraft(); draft.speed = .baud9600; draft.frequencyMHz = "145.01"
        do { _ = try await radio.session().run(apply: draft); preconditionFailure("Read-back mismatch accepted") } catch {}
        precondition(radio.mode == 2 && radio.speed == 0 && radio.frequencies[0] == 144_390_000 && radio.closed)
        precondition(!radio.commands.contains { $0.hasPrefix("FQ 1,") || $0.hasPrefix("MD 1,") })
        let route = TestKenwoodTransport(); route.kissUSB = false
        do { _ = try await route.session().run(apply: KenwoodSetupDraft()); preconditionFailure("Wrong USB route accepted") }
        catch { precondition(error.localizedDescription.contains("983")) }
        precondition(route.mode == 0 && route.closed)
        let unsupported = TestKenwoodTransport(); unsupported.unsupported = ["AS", "FQ 1", "VM 1", "MD 1"]
        let partial = try await unsupported.session().run()
        precondition(partial.speed == nil && partial.bands[.b]?.frequency == nil)
        let memory = TestKenwoodTransport(); memory.memories[0] = 1
        var frequency = KenwoodSetupDraft(); frequency.frequencyMHz = "145.01"
        do { _ = try await memory.session().run(apply: frequency); preconditionFailure("Memory source was overwritten") } catch {}
        precondition(memory.memories[0] == 1 && !memory.commands.contains { $0.hasPrefix("VM 0,") || $0.hasPrefix("FQ 0,") })
        let other = TestKenwoodTransport(); other.model = "TH-D75"
        do { _ = try await other.session().run(); preconditionFailure("Unverified model accepted") } catch {}
        precondition(other.commands == ["ID"])
        let stale = TestKenwoodTransport()
        let expected = try await stale.session().run()
        stale.closed = false; stale.frequencies[0] = 145_010_000
        do { _ = try await stale.session().run(apply: KenwoodSetupDraft(), expected: expected); preconditionFailure("Stale settings overwrote a front-panel change") } catch {}
        precondition(stale.frequencies[0] == 145_010_000 && !stale.commands.contains { $0.hasPrefix("FQ 0,") })
        print("PASS: failed verification rollback, wrong-interface detection, optional unsupported fields, memory preservation and model gating")
    }

    @MainActor static func checkModel() async throws {
        let port = SerialPacketPort(id: "test", name: "TH-D74", path: "/dev/test", isKenwood: true)
        let radio = TestKenwoodTransport()
        let model = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in radio }, recovery: { _, _ in })
        let refused = await model.execute(portID: port.id, baud: 9_600, apply: true)
        precondition(refused == nil && model.failed && radio.commands.isEmpty)
        let read = await model.execute(portID: port.id, baud: 9_600, apply: false)
        precondition(read?.model == "TH-D74" && model.settings != nil && !model.isBusy && !model.failed)
        model.selectBand(.b)
        precondition(model.draft.frequencyMHz == "433.000000" && model.draft.squelch == 3)
        model.selectBand(.a)
        precondition(model.draft.squelch == 2)
        model.selectBand(.b)
        model.draft.mode = .kiss; model.draft.speed = .baud9600
        let result = await model.execute(portID: port.id, baud: 9_600, apply: true)
        precondition(result?.mode == .kiss && result?.band == .b && result?.speed == .baud9600 && !model.failed)
        model.reset()
        precondition(model.settings == nil)
        let missing = KenwoodSetupModel(discover: { [] }, connect: { _, _ in preconditionFailure("Opened an absent device") })
        let absent = await missing.execute(portID: "missing", baud: 9_600, apply: false)
        precondition(absent == nil && missing.failed && missing.settings == nil && !missing.isBusy)
        print("PASS: setup read-before-apply, band drafts, model results, port identity, status and missing-device handling")
    }

    static func checkCancellation() async throws {
        let radio = TestKenwoodTransport(); radio.mode = 2; radio.stall = ["AS"]
        let task = Task.detached { try await radio.session().run() }
        for _ in 0..<500 {
            if radio.lock.withLock({ radio.commands.contains("AS") }) { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        task.cancel()
        do { _ = try await task.value; preconditionFailure("Cancelled read succeeded") } catch {}
        precondition(radio.lock.withLock { radio.mode == 2 && radio.closed })
        print("PASS: cancellation restores KISS in a cleanup task and releases the serial interface")
    }

    @MainActor static func checkGuidedConfiguration() async throws {
        let port = SerialPacketPort(id: "guided", name: "TH-D74", path: "/dev/test", isKenwood: true)
        for mode in [KenwoodTNCMode.aprs, .kiss] {
            let radio = TestKenwoodTransport()
            radio.band = 1; radio.speed = 1; radio.modulations[1] = 6; radio.beacon = 2
            let model = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in radio }, recovery: { _, _ in })
            _ = await model.execute(portID: port.id, baud: 9_600, apply: false)
            let before = radio.commands
            model.prepare(for: mode)
            precondition(model.guidedMode == mode && model.draft.mode == mode && model.draft.band == .b)
            precondition(model.draft.frequencyMHz == "144.390000" && model.draft.speed == .baud1200 && model.problem == nil)
            precondition(model.draft.squelch == 3, "Guided configuration changed the existing squelch")
            precondition(radio.commands == before && radio.mode == 0 && radio.speed == 1 && radio.frequencies[1] == 433_000_000,
                         "Preparing a guided preview changed the radio")
            let applied = await model.execute(portID: port.id, baud: 9_600, apply: true)
            precondition(applied?.mode == mode && applied?.band == .b && applied?.speed == .baud1200)
            precondition(applied?.bands[.b]?.frequency == 144_390_000 && radio.modulations[1] == 0 && radio.frequencies[0] == 144_390_000)
            precondition(radio.beacon == (mode == .aprs ? 0 : 2))
            model.useManualSetup()
            model.draft.frequencyMHz = "145.010000"; model.draft.speed = .baud9600
            model.draft.squelch = 4
            let adjusted = await model.execute(portID: port.id, baud: 9_600, apply: true)
            precondition(model.guidedMode == nil && adjusted?.speed == .baud9600 && adjusted?.bands[.b]?.frequency == 145_010_000,
                         "Guided configuration overwrote a later manual adjustment")
            precondition(adjusted?.bands[.b]?.squelch == 4 && radio.squelches[1] == 4)
        }
        let memory = TestKenwoodTransport(); memory.band = 1; memory.memories[1] = 1
        let model = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in memory }, recovery: { _, _ in })
        _ = await model.execute(portID: port.id, baud: 9_600, apply: false)
        model.prepare(for: .kiss)
        precondition(model.problem == nil && model.changes.contains { $0.contains("Memory 034 → VFO") })
        let before = memory.commands
        model.useManualSetup()
        precondition(model.problem?.contains("VFO") == true)
        let refused = await model.execute(portID: port.id, baud: 9_600, apply: true)
        precondition(refused == nil && memory.commands == before && memory.memories[1] == 1)
        model.prepare(for: .kiss)
        let accepted = await model.execute(portID: port.id, baud: 9_600, apply: true)
        precondition(accepted?.bands[.b]?.memoryMode == 0 && accepted?.bands[.b]?.frequency == 144_390_000)
        let unsupported = TestKenwoodTransport(); unsupported.unsupported = ["AS", "MD 0"]
        let partial = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in unsupported }, recovery: { _, _ in })
        _ = await partial.execute(portID: port.id, baud: 9_600, apply: false)
        partial.prepare(for: .aprs)
        precondition(partial.problem?.contains("all settings") == true)
        let queries = unsupported.commands
        let blocked = await partial.execute(portID: port.id, baud: 9_600, apply: true)
        precondition(blocked == nil && unsupported.commands == queries)
        partial.useManualSetup()
        precondition(partial.problem == nil)
        partial.reset()
        precondition(partial.guidedMode == nil && partial.settings == nil)
        let route = TestKenwoodTransport(); route.mode = 2; route.kissUSB = false
        let routed = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in route }, recovery: { _, _ in })
        _ = await routed.execute(portID: port.id, baud: 9_600, apply: false)
        routed.prepare(for: .kiss)
        precondition(routed.problem?.contains("983") == true, "KISS on another interface was shown as ready on USB")
        print("PASS: guided previews never write, memory-to-VFO is explicit, manual source protection remains, and unsupported settings block guided apply")
    }

    @MainActor static func checkGuidedPacketBand() async throws {
        for mode in [KenwoodTNCMode.aprs, .kiss] {
            let radio = TestKenwoodTransport(); radio.band = 1; radio.frequencies[0] = 146_520_000
            let port = SerialPacketPort(id: "guided-band-qa", name: "TH-D74", path: "/dev/qa", isKenwood: true)
            let model = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in radio }, recovery: { _, _ in })
            let before = try await radio.session().run()
            _ = await model.execute(portID: port.id, baud: 9600, apply: false)
            model.prepare(for: mode); model.selectBand(.a)
            precondition(model.draft.band == .a && model.draft.frequencyMHz == "144.390000" && model.draft.speed == .baud1200)
            let result = await model.execute(portID: port.id, baud: 9600, apply: true)
            precondition(result?.band == .a && result?.mode == mode && result?.bands[.a]?.frequency == 144_390_000)
            precondition(result?.bands[.b] == before.bands[.b], "Band A preset changed Band B settings")
            precondition(!radio.commands.contains { $0.hasPrefix("FQ 1,") || $0.hasPrefix("MD 1,") || $0.hasPrefix("PC 1,") })
        }
        print("PASS: guided Band A APRS/KISS presets use 144.390/1200/FM and preserve every Band B setting")
    }

    static func sourceRadio(_ band: KenwoodBand, source: Int, sameFrequency: Bool = false) -> TestKenwoodTransport {
        let radio = TestKenwoodTransport(); radio.mode = 2; radio.band = 1 - band.rawValue
        radio.memories[band.rawValue] = source
        radio.frequencies[band.rawValue] = sameFrequency ? 144_390_000 : 146_520_000
        radio.modulations[band.rawValue] = sameFrequency ? 2 : 0
        radio.vfoFrequencies[band.rawValue] = 145_000_000
        radio.vfoModulations[band.rawValue] = 2
        return radio
    }

    static func checkSingleBandPacketSetup() async throws {
        for target in KenwoodBand.allCases {
            let other = 1 - target.rawValue
            for display in [0, 1] {
                for initial in [0, 1, 2] {
                    for mode in [KenwoodTNCMode.aprs, .kiss] {
                        let radio = TestKenwoodTransport()
                        radio.requiresActivePacketBand = true; radio.rejectsRedundantOff = true
                        radio.mode = initial; radio.band = other; radio.controlBand = other; radio.dualBand = display
                        radio.frequencies[target.rawValue] = 144_390_000
                        radio.memories[other] = 1
                        let original = try await radio.session().run()
                        var draft = original.draft(); draft.band = target; draft.mode = mode
                        draft.frequencyMHz = "144.390000"; draft.squelch = original.bands[target]?.squelch
                        let count = radio.commands.count
                        let changes = try draft.changes(from: original)
                        precondition(changes.contains { $0.hasPrefix("Active band:") } == (display == 1))
                        precondition(radio.commands.count == count, "Preview changed the radio")
                        let recovery = SourceRecovery()
                        let result = try await radio.session().run(apply: draft, expected: original, beforeApply: {
                            precondition(!radio.lock.withLock { radio.commands.dropFirst(count).contains("BC \(target.rawValue)") },
                                         "Active band changed before recovery was saved")
                            recovery.save($0)
                        })
                        precondition(recovery.snapshot == original)
                        precondition(result.controlBand == (display == 1 ? target.rawValue : other) && result.dualBand == display)
                        precondition(result.band == target && result.mode == mode && result.bands == original.bands)
                        let writes = Array(radio.commands.dropFirst(count))
                        precondition(!writes.contains { $0.hasPrefix("DL ") || $0.hasPrefix("FQ \(other),") || $0.hasPrefix("VM \(other),") || $0.hasPrefix("PC \(other),") || $0.hasPrefix("SQ \(other),") })
                        if display == 1 {
                            precondition(writes.firstIndex(of: "BC \(target.rawValue)")! < writes.firstIndex(of: "TN \(mode.rawValue),\(target.rawValue)")!)
                        } else { precondition(!writes.contains { $0.hasPrefix("BC ") }) }
                        let reread = try await radio.session().run(); precondition(reread == result)
                        _ = try await radio.session().restoreConfiguration(original, expected: reread) { _ in }
                        let restored = try await radio.session().run(); precondition(restored == original)
                    }
                }
            }
            for failure in ["BC", "TN", "route"] {
                let radio = TestKenwoodTransport(); radio.requiresActivePacketBand = true
                radio.band = other; radio.controlBand = other; radio.dualBand = 1
                let original = try await radio.session().run()
                var draft = original.draft(); draft.band = target; draft.mode = .kiss
                draft.frequencyMHz = "144.390000"; draft.squelch = original.bands[target]?.squelch
                if failure == "route" { radio.kissUSB = false } else { radio.ignoreNextSet = failure }
                do {
                    _ = try await radio.session().run(apply: draft, expected: original)
                    preconditionFailure("Unverified single-band handoff succeeded")
                } catch {
                    if failure == "BC" { precondition(error.localizedDescription.contains("Could not activate \(target.label)")) }
                    if failure == "TN" { precondition(error.localizedDescription.contains("did not accept KISS") && error.localizedDescription.contains("single-band")) }
                }
                let restored = try await radio.session().run(); precondition(restored == original, "Failed \(failure) did not restore both bands/TNC/display")
            }
            // Cancel after BC and Call/memory -> VFO changes: full rollback must
            // restore the original active band and hidden VFO before original KISS.
            let cancelled = sourceRadio(target, source: 1)
            cancelled.requiresActivePacketBand = true; cancelled.dualBand = 1; cancelled.controlBand = other
            let original = try await cancelled.session().run()
            var draft = original.draft(); draft.band = target; draft.mode = .kiss
            draft.frequencyMHz = "144.390000"; draft.allowVFOTransition = true
            let proposed = draft, command = "TN 2,\(target.rawValue)"
            let task = Task.detached {
                try await cancelled.session().run(apply: proposed, expected: original, beforeApply: { _ in
                    cancelled.lock.withLock { cancelled.stall = [command] }
                })
            }
            for _ in 0..<1000 {
                if cancelled.lock.withLock({ cancelled.commands.contains(command) }) { break }
                try await Task.sleep(for: .milliseconds(2))
            }
            precondition(cancelled.lock.withLock { cancelled.commands.contains(command) && cancelled.controlBand == target.rawValue })
            task.cancel(); cancelled.lock.withLock { cancelled.stall = [] }
            do { _ = try await task.value; preconditionFailure("Cancelled single-band apply succeeded") } catch {}
            let restored = try await cancelled.session().run(); precondition(restored == original)
        }
        let radio = TestKenwoodTransport(); radio.dualBand = 1
        let original = try await radio.session().run()
        var draft = original.draft(); draft.mode = .kiss
        let changes = try draft.changes(from: original)
        precondition(!changes.contains { $0.hasPrefix("Active band:") })
        _ = try await radio.session().run(apply: draft, expected: original)
        precondition(!radio.commands.contains { $0.hasPrefix("BC ") }, "Already-active packet band rewrote BC")
        var missing = original; missing.controlBand = nil
        do { _ = try draft.changes(from: missing); preconditionFailure("Single-band setup accepted unknown active band") }
        catch { precondition(error.localizedDescription.contains("did not report its active band")) }
        draft.mode = .off; draft.band = .b; draft.frequencyMHz = "433.000000"
        let offChanges = try draft.changes(from: missing)
        precondition(!offChanges.contains { $0.hasPrefix("Active band:") })
        missing.dualBand = nil; draft.mode = .kiss
        _ = try draft.changes(from: missing) // Preserve optional-query compatibility.
        print("PASS: single/dual A/B APRS/KISS handoff from Off/APRS/KISS, explicit preview, recovery-before-BC, both-band preservation, saved restore, BC/TN/USB failures and cancelled full rollback")
    }

    static func checkGuidedSourceTransition() async throws {
        for band in KenwoodBand.allCases {
            for source in [1, 2] {
                for mode in [KenwoodTNCMode.aprs, .kiss] {
                    let radio = sourceRadio(band, source: source, sameFrequency: mode == .aprs)
                    let original = try await radio.session().run()
                    var draft = original.draft(); draft.band = band; draft.mode = mode
                    draft.frequencyMHz = "144.390000"; draft.squelch = original.bands[band]?.squelch
                    draft.allowVFOTransition = true
                    let before = radio.commands
                    let changes = try draft.changes(from: original)
                    precondition(changes.contains { $0.contains("→ VFO") } && before == radio.commands)
                    let recovery = SourceRecovery()
                    let result = try await radio.session().run(apply: draft, expected: original, beforeApply: { recovery.save($0) })
                    precondition(recovery.snapshot == original)
                    precondition(result.bands[band]?.memoryMode == 0 && result.bands[band]?.memoryChannel == nil)
                    precondition(result.bands[band]?.frequency == 144_390_000 && result.bands[band]?.modulation == 0)
                    let other: KenwoodBand = band == .a ? .b : .a
                    precondition(result.bands[other] == original.bands[other])
                    precondition(!radio.commands.dropFirst(before.count).contains { $0.hasPrefix("VM \(other.rawValue),") || $0.hasPrefix("FQ \(other.rawValue),") || $0.hasPrefix("MD \(other.rawValue),") })
                    let reread = try await radio.session().run()
                    precondition(result == reread, "Published applied settings differed from actual VFO state")
                    _ = try await radio.session().restoreConfiguration(original, expected: reread) { _ in }
                    let restored = try await radio.session().run()
                    precondition(restored == original, "Call/memory or hidden VFO was not restored")
                }
            }
        }
        for rejectedCommand in ["VM", "FQ", "MD"] {
            let radio = sourceRadio(.a, source: 2)
            let original = try await radio.session().run()
            var draft = original.draft(); draft.band = .a; draft.mode = .kiss
            draft.frequencyMHz = "144.390000"; draft.allowVFOTransition = true
            radio.ignoreNextSet = rejectedCommand
            do { _ = try await radio.session().run(apply: draft, expected: original); preconditionFailure("Unverified VFO change succeeded") } catch {}
            let restored = try await radio.session().run()
            precondition(restored == original, "Failed \(rejectedCommand) left Call/hidden VFO changed")
        }
        let radio = sourceRadio(.a, source: 1)
        let original = try await radio.session().run()
        var draft = original.draft(); draft.band = .a; draft.frequencyMHz = "144.390000"; draft.allowVFOTransition = true
        let commands = radio.commands.count
        do {
            _ = try await radio.session().run(apply: draft, expected: original, beforeApply: { _ in throw KenwoodControlError.message("Recovery unavailable") })
            preconditionFailure("Switched sources without saving recovery")
        } catch {}
        precondition(!radio.commands.dropFirst(commands).contains("VM 0,0"))
        let restored = try await radio.session().run(); precondition(restored == original)
        var partial = original; partial.bands[.a]?.vfoFrequency = nil
        do { _ = try draft.changes(from: partial); preconditionFailure("Missing hidden VFO accepted") } catch {}
        let cancelled = sourceRadio(.a, source: 2)
        let cancelOriginal = try await cancelled.session().run()
        var cancelDraft = cancelOriginal.draft(); cancelDraft.band = .a
        cancelDraft.frequencyMHz = "144.390000"; cancelDraft.allowVFOTransition = true
        let proposed = cancelDraft
        let task = Task.detached {
            try await cancelled.session().run(apply: proposed, expected: cancelOriginal, beforeApply: { _ in
                cancelled.lock.withLock { cancelled.stall = ["MD 0"] }
            })
        }
        for _ in 0..<1000 {
            if cancelled.lock.withLock({ cancelled.commands.contains("MD 0,0") }) { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        precondition(cancelled.lock.withLock { cancelled.commands.contains("MD 0,0") })
        task.cancel()
        cancelled.lock.withLock { cancelled.stall = [] }
        do { _ = try await task.value; preconditionFailure("Cancelled source transition succeeded") } catch {}
        let afterCancel = try await cancelled.session().run(); precondition(afterCancel == cancelOriginal)
        print("PASS: A/B Call/memory → VFO preview/apply, unchanged channels/other band, saved recovery, full restore, VM/FQ/MD failure rollback and cancellation")
    }

    static func liveRead(allowKISSExit: Bool = false) async throws {
        guard let port = SerialPacketPort.discover().first(where: \.supportsKenwoodSetup) else { throw SerialPacketError.unavailable }
        print("LIVE: querying \(port.name) on \(port.path); \(allowKISSExit ? "KISS exit/restoration allowed" : "no KISS exit"); no tuning, power or packet writes.")
        let connection = try SerialPacketConnection(port: port, baud: 9_600, allowWrites: true)
        let state = try await KenwoodControlSession(transport: connection).run(allowKISSExit: allowKISSExit)
        print("LIVE: model=\(state.model), firmware=\(state.firmware ?? "unknown"), TNC=\(state.mode.label), data=\(state.band.label), speed=\(state.speed?.label ?? "unsupported")")
        for band in KenwoodBand.allCases {
            print("LIVE: \(band.label) frequency=\(state.bands[band]?.frequency.map(KenwoodSetupDraft.mhz) ?? "unsupported") MHz, VFO=\(state.bands[band]?.memoryMode == 0), modulation=\(state.bands[band]?.modulation.map(String.init) ?? "unsupported"), squelch=\(state.bands[band]?.squelch.map(String.init) ?? "unsupported"), power=\(state.bands[band]?.power?.label ?? "unsupported")")
        }
        print("LIVE: configuration coverage: \(state.configurationProblem ?? "Restorable operating settings captured")")
        for band in KenwoodBand.allCases {
            print("LIVE: \(band.label) source=\(state.bands[band]?.sourceDescription ?? "unknown"), underlying VFO=\(state.bands[band]?.vfoFrequency.map(KenwoodSetupDraft.mhz) ?? "unsupported") MHz")
        }
        if CommandLine.arguments.contains("--export-live-baseline") {
            let value = RadioConfiguration(name: "Before Priority 2 hardware check", radioID: port.id, settings: state)
            try value.encoded().write(to: URL(fileURLWithPath: ".build/priority2-live-baseline.json"), options: .atomic)
        }
        print("LIVE: beacon control=\(state.beaconControl.map(String.init) ?? "unsupported"). Read-only check complete.")
    }

    static func liveKISSRead() async throws {
        guard let port = SerialPacketPort.discover().first(where: \.supportsKenwoodSetup) else { throw SerialPacketError.unavailable }
        var baseline: KenwoodSettings?
        for attempt in 1...3 {
            let connection = try SerialPacketConnection(port: port, baud: 9_600, allowWrites: true)
            let state = try await KenwoodControlSession(transport: connection).run()
            guard state.mode == .kiss && state.kissOnUSB else {
                throw KenwoodControlError.message("The radio was not found in KISS on USB. It was left in its reported mode; set KISS on the handheld before retrying.")
            }
            if let baseline, state != baseline { throw KenwoodControlError.message("The settings differed between repeated reads.") }
            baseline = state
            print("LIVE KISS READ \(attempt)/3: \(state.model), firmware=\(state.firmware ?? "unknown"), \(state.band.label), KISS restored on USB, settings unchanged.")
        }
        print("LIVE: three settings reads completed with KISS exit/restoration only. No frequency, speed, beacon-control, packet or PTT writes.")
    }
}
