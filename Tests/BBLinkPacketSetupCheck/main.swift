import Foundation

@main @MainActor struct PacketSetupChecks {
    static func main() async throws {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
        let suite = "PacketSetupCheck.\(UUID())"
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let radio = PacketRadio()
        var date = Date(timeIntervalSince1970: 1_800_000_000)
        let session = BBLinkAPRSSession(transport: radio, preferences: prefs, startTimers: false,
            setupSettle: .zero, setupTimeout: .milliseconds(200), now: { date })
        session.callsign = "N0CALL-1"
        session.connect(.init(id: radio.id, name: "B.B. Link"), allowTransmit: true)
        check(session.radioConnected, "Connect simulated radio")
        let setup = session.packetSetup
        await setup.read()
        check(session.packetSettings?.band == 1 && session.packetSettings?.selected.frequency == 144_390_000, "Read verified Band B tuning")
        check(radio.mode == 2 && radio.band == 1 && radio.dataPackets == 0 && !session.transmitEnabled, "Read resumes KISS without RF or transmit access")
        check(session.activitySnapshot?.tuning?.frequency == 144_390_000, "Activity uses radio read-back")
        for failure in ["first TN reply", "first Exit", "all Exits", "rejected TN"] {
            let peer = PacketRadio()
            let isolated = UserDefaults(suiteName: suite + failure)!
            defer { isolated.removePersistentDomain(forName: suite + failure) }
            let link = BBLinkAPRSSession(transport: peer, preferences: isolated, startTimers: false,
                setupSettle: .zero, setupTimeout: .milliseconds(30), now: { date })
            link.callsign = "N0CALL-1"
            link.connect(.init(id: peer.id, name: "B.B. Link"), allowTransmit: true)
            check(link.radioConnected, "Entry retry test radio did not connect")
            if failure == "first TN reply" { peer.dropped.insert("TN") }
            if failure == "first Exit" { peer.droppedExits = 1 }
            if failure == "all Exits" { peer.droppedExits = 10 }
            if failure == "rejected TN" { peer.rejected.insert("TN") }
            await link.packetSetup.read()
            if ["first TN reply", "first Exit"].contains(failure) {
                check(link.packetSettings?.band == 1 && peer.mode == 2 && link.running, "Lost initial probe/Exit recovers and restores KISS")
                check(peer.exits == (failure == "first Exit" ? 2 : 1), "Read retry changed Exit attempt bounds")
            } else {
                check(link.packetSettings == nil && !link.running && link.packetSetup.needsManualRecovery, "Failed entry exposed settings or skipped recovery guidance")
                check(peer.exits == (failure == "all Exits" ? 2 : 1), "Silent/rejected entry retries were unbounded")
            }
            check(peer.dataPackets == 0 && !link.transmitEnabled, "Entry retry enabled or sent RF")
            check(peer.commands.allSatisfy { !$0.contains(",") || $0 == "TN 2,1" }, "Entry/read retry changed packet settings")
            link.stop()
        }
        let a = PacketRadioPreset(name: "Band A test", band: 0, frequency: 145_825_000, bitsPerSecond: 9600)
        setup.save(a)
        check(setup.presets == [a], "Save phone preset without tuning")
        let before = radio.frequencies
        await setup.review(a)
        check(setup.preview?.changes.isEmpty == false && radio.frequencies == before, "Fresh preview reads without tuning")
        radio.display = 1
        await setup.applyReviewed()
        check(radio.frequencies == before && setup.preview == nil, "Changed display after preview is rejected")
        await setup.review(a)
        await setup.applyReviewed()
        check(radio.mode == 2 && radio.band == 0 && radio.active == 0 && radio.display == 1, "Apply activates A and keeps single-band display")
        check(radio.frequencies == [145_825_000, 144_390_000] && radio.speed == 1 && radio.dataPackets == 0, "Apply verifies frequency/speed and preserves other band without RF")
        check(setup.recovery?.settings.band == 1 && setup.recovery?.settings.bands.first?.frequency == 146_520_000, "Recovery saved before changing tuning")
        check(session.activitySnapshot?.tuning?.band == 0 && session.activitySnapshot?.tuning?.bitsPerSecond == 9600, "Activity reflects verified new packet band")
        session.setBeaconAccess(true)
        check(session.transmitEnabled && radio.dataPackets == 0, "Explicitly reenable reviews without a reconnect or RF")
        let b = PacketRadioPreset(name: "Return B", band: 1, frequency: 144_800_000, bitsPerSecond: 1200)
        let good = session.packetSettings!
        await setup.review(b)
        radio.dropped.insert("FQ 1,0144800000")
        await setup.applyReviewed()
        check(radio.frequencies[1] == 144_390_000 && radio.speed == 1 && radio.band == 0 && radio.active == 0, "Lost set acknowledgement rolls back partial tuning")
        check(session.packetSettings?.sameOperatingSettings(as: good) == true && !setup.needsManualRecovery, "Rollback verifies full focused snapshot")
        check(radio.dataPackets == 0 && radio.mode == 2, "Recovery sends no RF and restores KISS")
        await setup.review(b)
        radio.ignored.insert("FQ 1,0144800000")
        await setup.applyReviewed()
        radio.ignored.remove("FQ 1,0144800000")
        check(radio.frequencies[1] == 144_390_000 && radio.band == 0 && radio.speed == 1 && !setup.needsManualRecovery,
              "Acknowledged but ignored tuning fails read-back and restores baseline")
        await setup.review(b)
        radio.dropped.insert("TN 2,1")
        await setup.applyReviewed()
        check(radio.mode == 2 && radio.band == 0 && radio.frequencies[1] == 144_390_000, "Lost final KISS acknowledgement exits KISS before recovery ASCII")
        radio.sources[1] = 1
        radio.rejected.insert("FO 1")
        await setup.review(b)
        check(setup.preview == nil && radio.sources[1] == 1 && radio.mode == 2, "Missing underlying VFO recovery blocks source transition and preserves reception")
        radio.rejected.remove("FO 1")
        radio.sources[1] = 0
        await setup.review(b)
        date += 61
        let commandCount = radio.commands.count
        await setup.applyReviewed()
        check(radio.commands.count == commandCount, "Expired review writes nothing")
        radio.hook = { command in if command == "FQ 1,0144800000" { radio.hook = nil; session.setForeground(false) } }
        await setup.review(b)
        await setup.applyReviewed()
        check(!session.configuringRadio && session.running && !session.foreground && radio.mode == 2 && radio.band == 0, "Background interruption recovers existing KISS reception")
        check(radio.frequencies[1] == 144_390_000 && radio.speed == 1 && !session.transmitEnabled, "Background cancellation rolls back tuning and leaves RF off")
        session.setForeground(true)
        await setup.review(b)
        session.setForeground(false)
        check(setup.preview == nil && radio.mode == 2, "Leaving the app cancels settings review without entering command mode")
        session.setForeground(true)
        radio.model = "TH-D75"
        await setup.read()
        check(session.packetSettings == nil && radio.mode == 2 && session.running, "Unsupported model retains KISS reception without exposing configuration")
        radio.model = "TH-D74"
        radio.rejected.insert("FV")
        await setup.read()
        check(radio.mode == 2 && session.running && session.packetSettings == nil, "Unsupported read fails closed and restores packet mode")
        radio.rejected.remove("FV")
        await setup.read()
        radio.hook = { command in if command == "ID" { radio.hook = nil; session.stop() } }
        await setup.read()
        check(!session.running && !setup.busy && setup.needsManualRecovery, "Stop during setup prevents further control writes and records interruption")
        check(prefs.bool(forKey: "bbLinkSetupInterrupted"), "Recovery marker persists across launches")
        setup.acknowledgeManualRecovery()
        check(!setup.needsManualRecovery, "Manual handheld recovery acknowledgement is explicit")
        setup.delete(a.id)
        check(setup.presets.isEmpty, "Delete saved phone preset")
        let exact = try PacketRadioSettings.frequency("144.390001")
        check(exact == 144_390_001, "Parse MHz without floating-point rounding")
        check((try? PacketRadioSettings.frequency("144.390\rTN 2,1")) == nil, "Reject command text in frequency")
        check((try? PacketRadioSettings.frequency("144.3900001")) == nil, "Reject excess precision")
        check(!radio.commands.contains { $0.hasPrefix("VM ") && $0.contains(",") }, "Existing VFO-only presets need no source writes")
        check(radio.commands.allSatisfy { ["TN", "ID", "FV", "AS", "FQ", "MD", "VM", "BC", "DL", "FO", "MR"].contains(String($0.prefix(2))) }, "Only focused commands; no power, USB, PTT or beacon commands")

        for target in 0...1 {
            for source in [1, 2] {
                for display in 0...1 {
                    let peer = PacketRadio(); peer.sources[target] = source; peer.display = display; peer.active = 1 - target
                    peer.taggedMemoryReply = display == 0
                    if source == 2, target == 1, display == 0 { peer.callFrequencies[1] = 144_390_000 }
                    let phone = BBLinkAPRSSession(transport: peer, preferences: prefs, startTimers: false,
                        setupSettle: .zero, setupTimeout: .milliseconds(200), now: { date })
                    phone.connect(.init(id: peer.id, name: "B.B. Link"), allowTransmit: false)
                    let model = phone.packetSetup
                    let preset = PacketRadioPreset(name: "Guided VFO", band: target, frequency: 144_390_000, bitsPerSecond: 1200)
                    let oldVFO = peer.frequencies, oldModes = peer.modes, oldMemory = peer.memoryFrequencies, oldCall = peer.callFrequencies
                    await model.read()
                    let baseline = phone.packetSettings!
                    check(baseline.bands[target].canSwitchToVFO && baseline.bands[target].vfoFrequency == oldVFO[target], "Read hidden VFO and selected channel for recovery")
                    let beforeReview = peer.commands.count
                    await model.review(preset)
                    check(model.preview?.changes.contains { $0.contains("→ VFO") && $0.contains(source == 1 ? "Memory" : "Call") } == true,
                          "Review explicitly includes Call/memory → VFO")
                    check(!peer.commands.dropFirst(beforeReview).contains { $0.hasPrefix("VM ") && $0.contains(",") }, "Read/review never switch source")
                    peer.hook = { command in
                        if command == "VM \(target),0" {
                            check(model.recovery?.settings.sameOperatingSettings(as: baseline) == true,
                                  "Recovery with hidden VFO and source saved before VM write")
                        }
                    }
                    await model.applyReviewed(); peer.hook = nil
                    check(peer.sources[target] == 0 && peer.frequencies[target] == preset.frequency && peer.modes[target] == 0
                          && phone.packetSettings?.selected.source == 0, "Reviewed Apply switches source and verifies FM VFO")
                    check(peer.memoryFrequencies == oldMemory && peer.callFrequencies == oldCall && peer.memoryChannels == [34, 57],
                          "Saved channel contents and selected memory numbers are unchanged")
                    check(peer.frequencies[1 - target] == oldVFO[1 - target] && peer.modes[1 - target] == oldModes[1 - target]
                          && peer.sources[1 - target] == 0 && peer.display == display && peer.active == (display == 1 ? target : 1 - target),
                          "Preserve other band and display, handoff active band only for single display")
                    check(peer.mode == 2 && peer.band == target && peer.dataPackets == 0 && !phone.transmitEnabled,
                          "Guided VFO apply resumes receive-only KISS without RF")
                    phone.stop()
                }
            }
        }

        for source in [1, 2] {
            for failure in ["VM 1,0", "MD 1,0", "FQ 1,0144800000", "TN 2,1", "background", "ignored VM"] {
                let peer = PacketRadio(); peer.sources[1] = source; peer.band = 0; peer.active = 0; peer.display = 1; peer.modes[1] = 4
                let phone = BBLinkAPRSSession(transport: peer, preferences: prefs, startTimers: false,
                    setupSettle: .zero, setupTimeout: .milliseconds(50), now: { date })
                phone.connect(.init(id: peer.id, name: "B.B. Link"), allowTransmit: false)
                let model = phone.packetSetup
                let preset = PacketRadioPreset(name: "Recover source", band: 1, frequency: 144_800_000, bitsPerSecond: 9600)
                await model.review(preset)
                let baseline = model.preview!.baseline
                if failure == "background" {
                    peer.hook = { command in if command == "FQ 1,0144800000" { peer.hook = nil; phone.setForeground(false) } }
                } else if failure == "ignored VM" { peer.ignored.insert("VM 1,0") }
                else { peer.dropped.insert(failure) }
                await model.applyReviewed()
                check(phone.packetSettings?.sameOperatingSettings(as: baseline) == true && !model.needsManualRecovery,
                      "Failure after source transition restores selection, hidden VFO, packet/active band and speed")
                check(peer.sources[1] == source && peer.frequencies[1] == 144_390_000 && peer.modes[1] == 4
                      && peer.mode == 2 && peer.band == 0 && peer.active == 0 && peer.dataPackets == 0,
                      "Call/memory recovery verifies starting KISS state with no RF")
                phone.stop()
            }
        }
        for changed in ["hidden VFO", "memory channel", "missing memory read", "unsupported source"] {
            let peer = PacketRadio(); peer.sources[1] = 1
            let phone = BBLinkAPRSSession(transport: peer, preferences: prefs, startTimers: false,
                setupSettle: .zero, setupTimeout: .milliseconds(50), now: { date })
            phone.connect(.init(id: peer.id, name: "B.B. Link"), allowTransmit: false)
            let model = phone.packetSetup
            let preset = PacketRadioPreset(name: "Check baseline", band: 1, frequency: 144_390_000, bitsPerSecond: 1200)
            if changed == "missing memory read" { peer.rejected.insert("MR 1") }
            if changed == "unsupported source" { peer.sources[1] = 3 }
            await model.review(preset)
            if changed == "hidden VFO" { peer.frequencies[1] += 5_000 }
            if changed == "memory channel" { peer.memoryChannels[1] += 1 }
            await model.applyReviewed()
            check(!peer.commands.contains { $0.hasPrefix("VM ") && $0.contains(",") }
                  && peer.mode == 2 && model.preview == nil, "Missing/changed recovery or unsupported source prevents all source writes")
            phone.stop()
        }
        let legacy = Data("{\"band\":1,\"frequency\":144390000,\"mode\":0,\"source\":0}".utf8)
        let oldBand = try JSONDecoder().decode(PacketRadioBandState.self, from: legacy)
        check(oldBand.valid && oldBand.vfoFrequency == nil && oldBand.memoryChannel == nil, "Build-25 recovery data still decodes")
        print("PASS: \(checks) packet-setup assertions; identity/read-back, previews, presets, stale reviews, rollback, KISS restoration, background/stop and no RF.")
    }
}
