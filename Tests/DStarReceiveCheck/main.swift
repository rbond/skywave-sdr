import Foundation
@testable import SkywaveSDR

private func changes(_ commands: [String]) -> [String] {
    commands.filter { text in
        if text == "KISS_RETURN" { return true }
        let parts = text.split(separator: " ", maxSplits: 1)
        guard parts.count == 2 else { return false }
        return ["BC", "DL", "IO", "PT", "TN", "AS"].contains(String(parts[0])) || parts[1].contains(",")
    }
}

@MainActor private func wait(_ condition: () -> Bool) async {
    for _ in 0..<1000 { if condition() { return }; try? await Task.sleep(for: .milliseconds(5)) }
    preconditionFailure("D-STAR controls did not finish")
}

@MainActor private func check() async throws {
    for source in [0, 1, 2] {
        for band in KenwoodBand.allCases {
            let radio = TestKenwoodTransport()
            radio.requiresActiveTuningBand = true; radio.dualBand = 1
            radio.memories[band.rawValue] = source
            radio.modulations[band.rawValue] = 1
            let initial = try await radio.session().dstarReceive(.read)
            precondition(changes(radio.commands).isEmpty)
            let result = try await radio.session().dstarReceive(.tuneDV(band, 145_670_000), expected: initial)
            precondition(result.bands[band]?.frequency == 145_670_000 && result.bands[band]?.modulation == 1 && result.bands[band]?.memoryMode == 0)
            precondition(result.controlBand == band.rawValue && radio.closed)
            let squelch = try await radio.session().dstarReceive(.squelch(band, 4), expected: result)
            precondition(squelch.bands[band]?.squelch == 4)
            precondition(!radio.commands.contains { ["ME", "DC", "DS", "TX", "RX", "FO "].contains($0) })
        }
    }
    for rejected in ["MD", "FQ", "BC", "SQ"] {
        let radio = TestKenwoodTransport(); radio.memories[1] = 2; radio.modulations[1] = 1
        radio.requiresActiveTuningBand = true; radio.dualBand = 1
        let baseline = try await radio.session().dstarReceive(.read)
        radio.ignoreNextSet = rejected
        let command: DStarReceiveCommand = rejected == "SQ" ? .squelch(.b, 4) : .tuneDV(.b, 145_670_000)
        do { _ = try await radio.session().dstarReceive(command, expected: baseline); preconditionFailure("Rejected write was accepted") }
        catch { precondition(!error.localizedDescription.contains("could not be fully restored")) }
        let restored = try await radio.session().dstarReceive(.read)
        precondition(restored == baseline, "Failure recovery did not restore \(rejected), Call and hidden VFO")
    }
    let stale = TestKenwoodTransport()
    let baseline = try await stale.session().dstarReceive(.read)
    stale.frequencies[0] = 145_000_000
    let first = stale.commands.count
    do { _ = try await stale.session().dstarReceive(.tuneDV(.a, 145_670_000), expected: baseline); preconditionFailure() } catch {}
    precondition(changes(Array(stale.commands.dropFirst(first))).isEmpty)

    for reason in [0, 1, 2, 3] {
        let radio = TestKenwoodTransport()
        if reason == 0 { radio.memories[0] = 3; radio.modulations[0] = 7 }
        if reason == 1 { radio.mode = 1 }
        if reason == 2 { radio.beacon = 1 }
        let state = try await radio.session().dstarReceive(.read)
        let first = radio.commands.count
        do { _ = try await radio.session().dstarReceive(.tuneDV(.a, reason == 3 ? 14_074_000 : 145_670_000), expected: state); preconditionFailure() } catch {}
        precondition(changes(Array(radio.commands.dropFirst(first))).isEmpty)
    }
    let drSource = TestKenwoodTransport(); drSource.memories[0] = 3; drSource.modulations[0] = 7
    let drBaseline = try await drSource.session().dstarReceive(.read)
    let drSquelch = try await drSource.session().dstarReceive(.squelch(.a, 4), expected: drBaseline)
    precondition(drSquelch.bands[.a]?.memoryMode == 3 && drSquelch.bands[.a]?.modulation == 7 && drSquelch.bands[.a]?.squelch == 4)

    let cancelRadio = TestKenwoodTransport(); cancelRadio.memories[1] = 2; cancelRadio.stall.insert("MD 1,1")
    let cancellationBaseline = try await cancelRadio.session().dstarReceive(.read)
    let cancelled = Task.detached { try await cancelRadio.session(timeout: .seconds(2)).dstarReceive(.tuneDV(.b, 145_670_000), expected: cancellationBaseline) }
    await wait { cancelRadio.lock.withLock { cancelRadio.commands.contains("MD 1,1") } }
    cancelled.cancel()
    do { _ = try await cancelled.value; preconditionFailure() } catch {}
    let cancellationResult = try await cancelRadio.session().dstarReceive(.read)
    precondition(cancellationResult == cancellationBaseline && cancelRadio.closed)
    print("PASS: DV tuning/squelch on both bands, single-band activation ordering, DR source read/squelch, Call/memory-to-VFO safety, rejected writes and cancellation recovery including hidden VFO, stale/TNC/automatic-beacon/source/range rejection; no RF commands")

    let suite = "DStarReceiveQA-\(UUID())"
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let radio = TestKenwoodTransport(); radio.modulations[0] = 1
    let port = SerialPacketPort(id: "dstar-receive-qa", name: "TH-D74 QA", path: "/dev/no-physical-device", isKenwood: true)
    let controls = DStarReceiveControls(preferences: prefs, discover: { [port] }, connect: { _ in radio })
    let owner = UUID()
    precondition(KenwoodUseMonitor.shared.begin(id: owner, portID: port.id, owner: .kiss))
    controls.perform(.read, portID: port.id)
    precondition(!controls.busy && controls.failed && radio.commands.isEmpty)
    KenwoodUseMonitor.shared.end(owner)
    controls.perform(.read, portID: port.id)
    precondition(controls.busy && KenwoodUseMonitor.shared.use(for: port.id) != nil)
    await wait { !controls.busy }
    precondition(controls.snapshot != nil && KenwoodUseMonitor.shared.use(for: port.id) == nil)
    precondition(KenwoodBandMonitor.shared.remoteStatus(for: port.id)?.allSatisfy(\.valid) == true)
    let count = radio.commands.count
    controls.save(name: "Local DV", band: .a)
    precondition(controls.selections.count == 1 && radio.commands.count == count)
    let restored = DStarReceiveControls(preferences: prefs)
    precondition(restored.selections == controls.selections)
    let id = controls.selections[0].id
    controls.remove(id)
    precondition(controls.selections.isEmpty && radio.commands.count == count)
    let audioOwner = UUID()
    precondition(KenwoodUseMonitor.shared.begin(id: audioOwner, portID: port.id, owner: .dstar))
    controls.perform(.read, portID: port.id, audioOwner: audioOwner)
    await wait { !controls.busy }
    precondition(KenwoodUseMonitor.shared.use(for: port.id)?.id == audioOwner)
    KenwoodUseMonitor.shared.end(audioOwner)
    print("PASS: exclusive/read-only ownership, audio-owner reuse, verified DV persistence/removal without serial writes")

    // Receiver Setup and Local APRS Map each own an instance of this model.
    // Reproduce the post-data reminder without touching physical hardware.
    let setupRadio = TestKenwoodTransport(), aprsSetupRadio = TestKenwoodTransport()
    let setup = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in setupRadio })
    let aprsSetup = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in aprsSetupRadio })
    KenwoodUseMonitor.shared.requireDataModeAcknowledgement()
    let blockedSetup = await setup.execute(portID: port.id, baud: 115_200, apply: false)
    let blockedAPRS = await aprsSetup.execute(portID: port.id, baud: 115_200, apply: false)
    precondition(blockedSetup == nil && blockedAPRS == nil)
    precondition(setupRadio.commands.isEmpty && aprsSetupRadio.commands.isEmpty)
    precondition(setup.status.contains("Review Radio Control Recovery") && aprsSetup.status.contains("Review Radio Control Recovery"))
    let dataOwner = UUID()
    precondition(KenwoodUseMonitor.shared.begin(id: dataOwner, portID: port.id, owner: .dstarData))
    precondition(!KenwoodUseMonitor.shared.canAcknowledgeControlMode)
    KenwoodUseMonitor.shared.acknowledgeControlMode()
    precondition(KenwoodUseMonitor.shared.dataModeNeedsAcknowledgement)
    KenwoodUseMonitor.shared.end(dataOwner)
    precondition(KenwoodUseMonitor.shared.canAcknowledgeControlMode)
    // Represents the user's manual restoration and explicit confirmation.
    KenwoodUseMonitor.shared.acknowledgeControlMode()
    precondition(setup.blockedByOwnership && aprsSetup.blockedByOwnership)
    precondition(setup.statusForDisplay(ownershipBlocker: nil).contains("available"))
    precondition(aprsSetup.statusForDisplay(ownershipBlocker: nil).contains("available"))
    let restoredSetup = await setup.execute(portID: port.id, baud: 115_200, apply: false)
    let restoredAPRS = await aprsSetup.execute(portID: port.id, baud: 115_200, apply: false)
    precondition(restoredSetup != nil && restoredAPRS != nil && !setup.blockedByOwnership && !aprsSetup.blockedByOwnership)
    precondition(!setupRadio.commands.isEmpty && !aprsSetupRadio.commands.isEmpty && KenwoodUseMonitor.shared.uses.isEmpty)
    print("PASS: post-D-STAR guard blocks both setup-model readers without serial traffic, cannot clear during a data session, and explicit manual-control acknowledgement restores reads in both models")
}

@_cdecl("dstar_receive_check_main")
func dstarReceiveCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        var finished = false
        Task { @MainActor in
            if CommandLine.arguments.contains("--live-read") {
                let ports = SerialPacketPort.discover().filter(\.supportsKenwoodSetup)
                guard ports.count == 1 else { fatalError("Need exactly one TH-D74") }
                let controls = DStarReceiveControls()
                controls.perform(.read, portID: ports[0].id)
                await wait { !controls.busy }
                guard let snapshot = controls.snapshot else { fatalError(controls.status) }
                try! JSONEncoder().encode(snapshot).write(to: URL(fileURLWithPath: ".build/dstar-controls/production-read.json"))
                for band in KenwoodBand.allCases {
                    let value = snapshot.bands[band]!
                    print("LIVE READ:", band.label, value.frequency ?? 0, "Hz; mode", value.modulation ?? -1, "; source", value.memoryMode ?? -1, "; squelch", value.squelch ?? -1)
                }
                precondition(KenwoodUseMonitor.shared.uses.isEmpty)
                print("PASS: production receive controller read/cached both bands and closed serial without setting writes")
                finished = true; return
            }
            do { try await check() }
            catch { fatalError(error.localizedDescription) }
            finished = true
        }
        while !finished { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    }
    return 0
}
