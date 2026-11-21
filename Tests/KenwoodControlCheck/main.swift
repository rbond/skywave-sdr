import Darwin
import Foundation

@main struct KenwoodChecks {
    static func main() async throws {
        checkFramer()
        try checkDrafts()
        try await checkQueries()
        try await checkKISSTransitions()
        try await checkApply()
        try await checkSquelch()
        try await checkFailures()
        try await checkCancellation()
        try await checkModel()
        try await checkGuidedConfiguration()
        if CommandLine.arguments.contains("--live-read") {
            do { try await liveRead() }
            catch { print("LIVE READ FAILED:", error.localizedDescription); exit(1) }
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
                precondition(radio.commands[..<write].contains("TN 0,\(band.rawValue)"))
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
        let model = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in radio })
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
            let model = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in radio })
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
        let model = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in memory })
        _ = await model.execute(portID: port.id, baud: 9_600, apply: false)
        model.prepare(for: .kiss)
        precondition(model.problem?.contains("VFO") == true)
        let before = memory.commands
        let refused = await model.execute(portID: port.id, baud: 9_600, apply: true)
        precondition(refused == nil && memory.commands == before && memory.memories[1] == 1)
        memory.memories[1] = 0
        _ = await model.execute(portID: port.id, baud: 9_600, apply: false)
        model.prepare(for: .kiss)
        precondition(model.problem == nil)
        let unsupported = TestKenwoodTransport(); unsupported.unsupported = ["AS", "MD 0"]
        let partial = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in unsupported })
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
        let routed = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in route })
        _ = await routed.execute(portID: port.id, baud: 9_600, apply: false)
        routed.prepare(for: .kiss)
        precondition(routed.problem?.contains("983") == true, "KISS on another interface was shown as ready on USB")
        print("PASS: guided APRS/KISS previews never write, verified presets retain the data band, manual overrides survive, and memory/unsupported settings block guided apply")
    }

    static func liveRead() async throws {
        guard let port = SerialPacketPort.discover().first(where: \.supportsKenwoodSetup) else { throw SerialPacketError.unavailable }
        print("LIVE: querying \(port.name) on \(port.path); no KISS exit or setting writes.")
        let connection = try SerialPacketConnection(port: port, baud: 9_600, allowWrites: true)
        let state = try await KenwoodControlSession(transport: connection).run(allowKISSExit: false)
        print("LIVE: model=\(state.model), firmware=\(state.firmware ?? "unknown"), TNC=\(state.mode.label), data=\(state.band.label), speed=\(state.speed?.label ?? "unsupported")")
        for band in KenwoodBand.allCases {
            print("LIVE: \(band.label) frequency=\(state.bands[band]?.frequency.map(KenwoodSetupDraft.mhz) ?? "unsupported") MHz, VFO=\(state.bands[band]?.memoryMode == 0), modulation=\(state.bands[band]?.modulation.map(String.init) ?? "unsupported")")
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
