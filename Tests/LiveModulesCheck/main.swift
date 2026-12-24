import Foundation
@testable import SkywaveSDR

private func wav() -> Data {
    var bytes = Data("RIFF".utf8)
    func add<T: FixedWidthInteger>(_ v: T) {
        var value = v.littleEndian
        withUnsafeBytes(of: &value) { bytes.append(contentsOf: $0) }
    }
    add(UInt32(36 + 16 + 160))
    bytes.append(contentsOf: "WAVEfmt ".utf8)
    add(UInt32(16)); add(UInt16(1)); add(UInt16(1))
    add(UInt32(8000)); add(UInt32(16000)); add(UInt16(2)); add(UInt16(16))
    bytes.append(contentsOf: "LIST".utf8); add(UInt32(8)); bytes.append(contentsOf: "PRIVATE!".utf8)
    bytes.append(contentsOf: "data".utf8); add(UInt32(160)); bytes.append(Data(repeating: 0, count: 160))
    return bytes
}

private func runChecks() async throws {
    let env = ProcessInfo.processInfo.environment
    let port = UInt16(env["SKYWAVE_CHECK_PORT"]!)!, now = Date()
    let wire = try LiveStationTransport(destination: .local, token: env["SKYWAVE_PUBLISH_TOKEN"]!, loopbackPort: port)
    let track = AircraftTrack(id: 0xabc123, callsign: "SYN1", altitudeFeet: 12700,
                              groundSpeedKnots: 250, trueTrackDegrees: 30, verticalRateFeetPerMinute: -510,
                              lastSeen: now, position: .init(latitude: 35.5, longitude: -76, receivedAt: now))
    let air = LiveStationSources.aircraft([track, track, AircraftTrack(id: 0xabc124, lastSeen: now),
                                           AircraftTrack(id: 0xabc125, lastSeen: now.addingTimeInterval(-100))], now: now)
    precondition(air.count == 2 && air[0].id == "ABC123" && air[1].lat == nil)

    func report(_ raw: String, source: APRSReceiveSource.Kind = .sdr) -> APRSPacket {
        APRSPacket(tnc2: raw, time: now)!.received(on: .init(kind: source))
    }
    let packets = [report("TEST1>APRS:!3957.00N/07533.00W>PRIVATE!", source: .aprsIS),
                   report("TEST1>APRS::TEST3    :PRIVATE!"),
                   report("TEST1>APRS:T#123,123,000,255,080,010,10101010PRIVATE!"),
                   report("TEST1>APRS:!3557.00N/07633.00W>PRIVATE!"),
                   report("TEST2>APRS:!3957.00N/07533.00W>PRIVATE!", source: .aprsIS),
                   report("TEST3>APRS::TEST1    :PRIVATE!"),
                   report("TEST4>APRS:}OTHER>APRS:!3557.00N/07633.00W>PRIVATE!")]
    let rf = LiveStationSources.aprs(packets, since: now.addingTimeInterval(-10), now: now)
    precondition(rf.count == 1 && rf.first?.callsign == "TEST1" && rf.first?.lat == 35.95)
    precondition(rf.first?.telemetry != nil)
    precondition(LiveStationSources.aprs(packets, since: now.addingTimeInterval(1), now: now).isEmpty)
    let decodes = [FTDigitalMode.ft8, .ft4, .wspr, .jt9].map {
        FTDecode(time: now, mode: $0, frequency: 14074000, snr: -21, audioOffset: 1500, timingOffset: nil,
                 message: "CQ TEST1 FM15", details: .init(station: "TEST1", locator: "FM15"))
    }
    let digital = LiveStationSources.digital(decodes, now: now)
    precondition(digital.count == 3 && digital.allSatisfy { $0.grid == "FM15" })
    let clip = try LiveRecording(wav(), format: .wav, captured: now)
    precondition(clip.bytes.count == 204 && clip.wavRate == 8000 && clip.frames == 80)
    precondition(clip.bytes.range(of: Data("PRIVATE!".utf8)) == nil)
    precondition((try? LiveRecording(wav(), format: .cu8, captured: now)) == nil)
    precondition((try? LiveRecording(Data([0,1,2]), format: .cs16le, captured: now)) == nil)
    let iq = try LiveRecording(Data(repeating: 128, count: 4800), format: .cu8, captured: now)
    let clipMeta = try clip.metadata(slot: .rsp, title: "Silence", frequency: 6100000, rate: 8000, date: now, ttl: 3600)
    let iqMeta = try iq.metadata(slot: .rsp, title: "Synthetic", frequency: 6100000, rate: 240000, date: now, ttl: 3600)
    precondition(clipMeta.durationMs == 10 && iqMeta.durationMs == 10)
    print("PASS native RF-only APRS, telemetry, ADS-B positions and aging, digital filters, PCM metadata removal and raw I/Q validation")
    let clipId = try await wire.share(clip.bytes, metadata: clipMeta)
    let iqId = try await wire.share(iq.bytes, metadata: iqMeta)

    let rows: [[Float]] = [Array(repeating: -40, count: 16), Array(repeating: -110, count: 16)]
    var measurement = SignalMeasurements()
    measurement.lower = -8000
    measurement.upper = 8000
    measurement.rows = rows
    measurement.waterfallAges = [0, 0.25]
    let observation = SignalObservation(snapshot: RadioSnapshot(), rows: rows, frequency: 6100000, frozen: true,
                                        device: 1, generation: nil, capturedAt: now, receiverName: "PRIVATE!")
    var record = SignalDiscovery(target: observation, measurements: measurement, filter: nil, suggestions: ["PRIVATE!"])
    record.notes = "PRIVATE!"
    record.monitorFrequency = 6099900
    record.monitorPlanName = "PRIVATE!"
    let discovery = LiveDiscoverySelection(entry: record, classification: "Test carrier", clipId: clipId, iqId: iqId)
    let sample = try discovery.project(rows)
    precondition(sample.rows?.first?.first == 36 && sample.rows?.last?.last == 176 && sample.rowMs == 250)
    precondition(sample.calendarHz == 6099900 && sample.frequency == 6100000 && sample.id != record.id.uuidString)
    let hour = LiveStationItem.time(now) / 3600000 * 3600000
    let calendar = LiveStationItem(timestampMs: hour, frequency: 6099900, label: "Test profile", unit: "seconds", checks: 77, active: 0)
    let modules: [(LiveModule, [LiveStationItem])] = [
        (.aircraft, air), (.aprs, rf), (.digital, digital), (.calendar, [calendar]), (.discoveries, [sample])
    ]
    for (module, items) in modules {
        let key = LiveModuleKey(slot: .rsp, module: module)
        let snapshot = LiveStationSnapshot(key, items: items, homeGrid: "fn20")
        precondition(snapshot.homeGrid == (module == .digital ? "FN20" : nil))
        let payload = try JSONEncoder().encode(snapshot)
        precondition(payload.range(of: Data("PRIVATE!".utf8)) == nil)
        try await wire.send(snapshot)
    }
    let withdraw = LiveModuleKey(slot: .rtl, module: .aircraft)
    try await wire.send(.init(withdraw, items: air))
    try await wire.send(.init(withdraw, items: []))
    print("PASS Swift publisher → isolated Go account relay, five modules, linked discovery, WAV, I/Q and withdrawal")
}

@_cdecl("live_modules_check_main")
func liveModulesCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        var result: Int32?
        Task { @MainActor in
            do { try await runChecks(); result = 0 }
            catch { print("FAIL station publication: " + error.localizedDescription); result = 1 }
        }
        while result == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result!
    }
}
