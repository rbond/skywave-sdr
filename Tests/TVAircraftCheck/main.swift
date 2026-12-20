import Foundation
@testable import SkywaveSDR

private final class TestRadio: ScanRadio, @unchecked Sendable {
    var state = RadioSnapshot(tunedFrequency: 94_900_000)
    var stalled = false
    func discover() {}
    func start(device: UInt32, frequency: UInt32) {
        state.running = true
        state.deskGainDevice = device
        state.tunedFrequency = frequency
        state.spectrum = [-70, -30, -70]
    }
    func stop() { state.running = false }
    func tune(_ frequency: UInt32) { state.tunedFrequency = frequency }
    func tune(_ frequency: UInt32, mode: ReceiverMode?) {
        tune(frequency)
        if let mode { state.mode = mode }
        state.tuneEpoch += 1
    }
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int {
        tune(frequency, mode: mode)
        return state.tuneEpoch
    }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) {
        (state.tunedFrequency, state.mode, 0, state.running)
    }
    func snapshot() -> RadioSnapshot {
        if !stalled { state.frame += 1 }
        return state
    }
    func setMode(_ mode: ReceiverMode) { state.mode = mode }
    func setAntenna(_ antenna: ReceiverAntenna) { state.receiverAntenna = antenna }
    func selectHDProgram(_ value: UInt32) {}
    func setScanMuted(_ value: Bool) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
}

@MainActor private func waitFor(_ label: String, _ ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !ready() {
        precondition(ContinuousClock.now < deadline, "Timed out waiting for \(label)")
        try await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor private func checkAircraft() async throws {
    let suite = "TVAircraftCheck.\(UUID())"
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    prefs.set(Int(ReceiverAntenna.highZ.rawValue), forKey: "ReceiverAntenna")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let desk = TestRadio(), spare = TestRadio()
    let rtl = RadioDevice(id: 0, name: "RTL-SDR", identity: "test-rtl")
    let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "RSP2pro", family: .sdrplay, identity: "test-rsp")
    let session = RadioSession(radio: desk, preferences: prefs,
        pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
        transmissionFolder: folder.appendingPathComponent("clips"), backgroundRadio: spare,
        kenwoodRemoteAPRS: KenwoodRemoteAPRS(inbox: APRSMessageInbox(historyURL: nil), preferences: prefs))
    let owner = UUID(), observer = UUID()
    @MainActor func state() -> RemoteAircraftState { session.remoteAircraftState(for: owner) }
    @MainActor func rejectStart(_ receiverID: String) {
        do {
            try session.startRemoteAircraft(receiverID: receiverID, owner: observer)
            preconditionFailure("Accepted an unavailable ADS-B receiver")
        } catch {}
    }

    desk.state.devices = [rtl]
    session.updateReceiverSelection(desk.state.devices)
    let idle = state()
    precondition(idle.valid && !idle.running && !idle.canStop && idle.receivers.count == 1)
    desk.state.devices.append(rsp)
    session.updateReceiverSelection(desk.state.devices)
    desk.start(device: rtl.id, frequency: 94_900_000)
    let available = state().receivers
    precondition(available.count == 1 && available[0].id != idle.receivers[0].id)
    let spareID = available[0].id
    rejectStart(idle.receivers[0].id)
    // A different radio with the same device index must not inherit the selection.
    desk.state.devices[1] = RadioDevice(id: rsp.id, name: rsp.name, family: .sdrplay, identity: "replacement")
    session.updateReceiverSelection(desk.state.devices)
    rejectStart(spareID)
    desk.state.devices[1] = rsp
    session.updateReceiverSelection(desk.state.devices)

    // A phone may acquire a receiver after the TV opened the picker.
    let phone = PhoneReceiverSession(device: rsp, radio: TestRadio(), antenna: .a)
    phone.owners.insert(UUID())
    session.phoneReceiverSessions[rsp.physicalIdentity] = phone
    precondition(state().receivers.isEmpty)
    rejectStart(spareID)
    session.phoneReceiverSessions[rsp.physicalIdentity] = nil
    let lease = try session.registry.acquire(endpointID: rsp.connectionEndpoint.id, driver: .sdrplay, access: .exclusive)
    precondition(state().receivers.isEmpty)
    rejectStart(spareID)
    session.registry.release(lease)
    precondition(!state().running && !spare.state.running)
    print("PASS free receiver choices and revalidation against Desk and phone activity")

    try session.startRemoteAircraft(receiverID: spareID, owner: owner)
    try await waitFor("spare ADS-B reception") { state().receiving }
    precondition(spare.state.deskGainDevice == rsp.id && spare.state.mode == .adsb)
    precondition(spare.state.tunedFrequency == AircraftSignalDecoder.frequency)
    precondition(spare.state.receiverAntenna == .a && session.selectedAntenna == .highZ)
    let now = Date()
    spare.state.aircraftMessages = 39
    spare.state.aircraft = [
        AircraftTrack(id: 0xA12345, callsign: "SIM123", altitudeFeet: 28_000, groundSpeedKnots: 427,
            trueTrackDegrees: 35, verticalRateFeetPerMinute: -640, lastSeen: now,
            position: .init(latitude: 33.62, longitude: -84.45, receivedAt: now)),
        AircraftTrack(id: 0xA12346, lastSeen: now,
            position: .init(latitude: 33.67, longitude: -84.47, receivedAt: now.addingTimeInterval(-46))),
        AircraftTrack(id: 0xA12347, lastSeen: now.addingTimeInterval(-91))
    ]
    let live = state()
    precondition(session.isLiveAircraftSnapshot(spare.snapshot()))
    var oldTuning = spare.snapshot()
    oldTuning.tuneEpoch += 1
    precondition(!session.isLiveAircraftSnapshot(oldTuning))
    precondition(live.valid && live.running && live.canStop && live.receivers.isEmpty && live.messages == 39)
    precondition(live.tracks.count == 2 && live.tracks.filter { $0.position != nil }.count == 1)
    precondition(live.tracks.contains { $0.id == 0xA12346 && $0.position == nil })
    let track = live.tracks.first { $0.id == 0xA12345 }
    precondition(track?.callsign == "SIM123" && track?.position?.longitude == -84.45)
    precondition(track?.altitudeFeet == 28_000 && track?.groundSpeedKnots == 427)
    precondition(track?.trueTrackDegrees == 35 && track?.verticalRateFeetPerMinute == -640)
    let watched = session.remoteAircraftState(for: observer)
    precondition(watched.receiving && !watched.canStop && watched.tracks.count == 2)
    let watch = FlightWatch(input: "AA123")!
    var alerts = FlightArrivals()
    @MainActor func arrivals() -> [UInt32] {
        let mapped = state().tracks.filter { $0.position != nil }
        return alerts.update(watch: watch, mapped: mapped.map { (id: $0.id, callsign: $0.callsign) })
    }
    spare.state.aircraft[1].callsign = "AAL0123"
    precondition(arrivals().isEmpty, "Stale fix triggered an alert")
    spare.state.aircraft[1].position = .init(latitude: 33.67, longitude: -84.47, receivedAt: Date())
    precondition(arrivals() == [0xA12346] && arrivals().isEmpty)
    print("PASS watched flight needs a current map fix and alerts once")
    rejectStart(spareID)
    precondition(!session.stopRemoteAircraft(owner: observer) && state().receiving)
    spare.stalled = true
    try await waitFor("stalled sample expiry") { !state().receiving }
    precondition(!session.isLiveAircraftSnapshot(spare.snapshot()))
    precondition(state().running && state().tracks.isEmpty && state().messages == 0)
    spare.stalled = false
    try await waitFor("sample recovery") { state().receiving && state().messages == 39 }
    precondition(session.stopRemoteAircraft(owner: owner))
    try await waitFor("owner cleanup") { !state().running }
    precondition(!spare.state.running && state().tracks.isEmpty && state().messages == 0)
    precondition(desk.state.running && desk.state.tuneEpoch == 0 && desk.state.tunedFrequency == 94_900_000)
    print("PASS live spare SDR reports, owner-only stop and independent listening")

    desk.stop()
    session.startAircraftTracking(receiverID: rtl.id)
    try await waitFor("Mac reception") { state().receiving }
    precondition(!state().canStop && !session.stopRemoteAircraft(owner: owner))
    precondition(state().tracks.isEmpty, "Previous aircraft leaked into a new session")
    desk.state.aircraft = [AircraftTrack(id: 0xABCD01, lastSeen: Date())]
    desk.state.aircraftMessages = 1
    precondition(state().tracks.first?.id == 0xABCD01)
    session.stopAircraftTracking()
    try await waitFor("Mac cleanup") { !state().running }
    precondition(!state().canStop && state().tracks.isEmpty)
    print("PASS observing Mac-owned tracking and clearing reports across sessions")
}

@_cdecl("tv_aircraft_check_main")
func runTVAircraftCheck() -> Int32 {
    MainActor.assumeIsolated {
        var done = false
        Task { @MainActor in
            do { try await checkAircraft() }
            catch { preconditionFailure("TV aircraft check failed: \(error)") }
            done = true
        }
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
