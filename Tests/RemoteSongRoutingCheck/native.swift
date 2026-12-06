import Foundation
@testable import SkywaveSDR

private enum RoutingFailure: Error, CustomStringConvertible {
    case failed(String)
    var description: String { switch self { case .failed(let message): message } }
}

/// Both engines are already running. Reading a song target must not acquire,
/// start, stop, tune or install an audio consumer on either one.
private final class RoutingRadio: ScanRadio, @unchecked Sendable {
    let devices: [RadioDevice]
    let deviceID: UInt32
    var frequency: UInt32
    var mode = ReceiverMode.broadcastFM
    var program: UInt32 = 0
    var generation = 31
    var running = true
    var replaying = false
    var starts = 0, stops = 0, tunes = 0, tapChanges = 0

    init(devices: [RadioDevice], deviceID: UInt32, frequency: UInt32) {
        self.devices = devices; self.deviceID = deviceID; self.frequency = frequency
    }
    func discover() {}
    func start(device: UInt32, frequency: UInt32) { starts += 1; running = true }
    func stop() { stops += 1; running = false }
    func tune(_ value: UInt32) { tunes += 1; frequency = value }
    func tune(_ value: UInt32, mode: ReceiverMode?) { tunes += 1; frequency = value }
    func scanTune(_ value: UInt32, mode: ReceiverMode) -> Int { tunes += 1; return 0 }
    func setMode(_ mode: ReceiverMode) { tunes += 1 }
    func selectHDProgram(_ value: UInt32) { tunes += 1 }
    func setScanMuted(_ value: Bool) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
    func setSongAudioTap(_ receive: (@Sendable (SongAudioFrame) -> Void)?) { tapChanges += 1 }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) {
        (frequency, mode, program, running)
    }
    func snapshot() -> RadioSnapshot {
        RadioSnapshot(devices: devices, status: running ? "Receiving" : "Stopped", running: running,
            spectrum: running ? [-80, -40, -80] : [], replaying: replaying,
            tunedFrequency: frequency, tuneEpoch: generation, mode: mode, deskGainDevice: deviceID)
    }
    func songAudioState() -> SongAudioState? {
        SongAudioState(frequency: frequency, mode: mode, program: program, generation: generation,
            available: running && mode.supportsSongIdentification, replaying: replaying)
    }
}

@MainActor
private func routingChecks() throws {
    var assertions = 0
    func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        assertions += 1
        if !condition() { throw RoutingFailure.failed(message) }
    }

    let suite = "RemoteSongRouting.\(UUID())"
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let folder = URL(fileURLWithPath: ".build/remote-song-routing/\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    // Same-model radios with duplicate serial text must still route by physical
    // connection identity. B intentionally differs from the Mac Desk receiver A.
    let a = RadioDevice(id: 0, name: "Identical SDR", identity: "duplicate-serial",
        physicalIdentity: "test-physical-a", provisionalIdentity: true)
    let b = RadioDevice(id: 1, name: "Identical SDR", identity: "duplicate-serial",
        physicalIdentity: "test-physical-b", provisionalIdentity: true)
    let devices = [a, b]
    let desk = RoutingRadio(devices: devices, deviceID: a.id, frequency: 99_500_000)
    let phone = RoutingRadio(devices: devices, deviceID: b.id, frequency: 101_100_000)
    let registry = RadioRegistry(preferences: preferences)
    let session = RadioSession(radio: desk, preferences: preferences,
        pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
        transmissionFolder: folder.appendingPathComponent("clips"),
        channelActivityURL: folder.appendingPathComponent("activity.json"), backgroundRadio: desk,
        independentRadioFactory: { _ in preconditionFailure("A song target must not create another receiver") },
        registry: registry)
    session.updateReceiverSelection(devices)
    session.deskReceiverSessions[a.physicalIdentity] = DeskReceiverSession(
        device: a, radio: desk, volume: 0.25, muted: false, antenna: .a)
    let route = PhoneReceiverSession(device: b, radio: phone, antenna: .a)
    let owner = UUID()
    route.owners.insert(owner)
    session.phoneReceiverSessions[b.physicalIdentity] = route

    let router = IPhoneReceiverRouter(session: session, findPorts: { [] }, findAudio: { [] })
    let keyA = IPhoneReceiverRouter.key(a), keyB = IPhoneReceiverRouter.key(b)
    try check(session.listeningReceiver?.physicalIdentity == a.physicalIdentity,
              "Fixture must keep the Mac Desk on physical receiver A")
    let selected = router.songIdentificationTarget(keyB)
    try check(selected.unavailableReason == nil, "The phone's active broadcast receiver must be available")
    try check((selected.radio as AnyObject?) === phone, "Selected phone B must resolve B's existing engine")
    try check(selected.source?.receiverID == b.physicalIdentity, "Source identity must describe physical B")
    try check(selected.source?.frequency == phone.frequency, "Source frequency must come from B, not Desk A")
    try check(selected.source?.tuneEpoch == phone.generation, "The stream generation must come from B")
    let mac = router.songIdentificationTarget(keyA)
    try check((mac.radio as AnyObject?) === desk && mac.source?.receiverID == a.physicalIdentity,
              "The Mac Desk receiver remains independently addressable")

    phone.frequency = desk.frequency
    let sameFrequency = router.songIdentificationTarget(keyB)
    try check((sameFrequency.radio as AnyObject?) === phone && sameFrequency.source?.receiverID == b.physicalIdentity,
              "Same-frequency radios must remain distinct physical sources")
    phone.mode = .hdRadio; phone.program = 2; phone.generation += 1
    let hd = router.songIdentificationTarget(keyB)
    try check(hd.unavailableReason == nil && hd.source?.mode == ReceiverMode.hdRadio.rawValue,
              "HD target must retain the production mode string")
    try check(hd.source?.program == 2 && hd.source?.tuneEpoch == phone.generation,
              "HD program and generation must describe the selected phone engine")

    for unsupported in ["kenwood:test", "local:radtel", "sdr:missing"] {
        let target = router.songIdentificationTarget(unsupported)
        try check(target.radio == nil && target.source == nil && target.unavailableReason != nil,
                  "Unsupported or unknown sources must not fall back to the Desk radio")
    }
    phone.mode = .broadcastFM; phone.running = false
    try check(router.songIdentificationTarget(keyB).unavailableReason != nil,
              "A stopped phone receiver must not be offered as live song audio")
    phone.running = true; phone.replaying = true
    try check(router.songIdentificationTarget(keyB).unavailableReason != nil,
              "Replay must not be offered as live song audio")
    phone.replaying = false; phone.mode = .amateurUSB
    try check(router.songIdentificationTarget(keyB).unavailableReason != nil,
              "An unsupported demodulation mode must not start identification")
    phone.mode = .broadcastFM; route.closing = true
    try check(router.songIdentificationTarget(keyB).unavailableReason != nil,
              "A closing phone route must remain unavailable")
    route.closing = false
    try check(router.songIdentificationTarget(keyB).unavailableReason == nil,
              "Returning to live broadcast reception restores availability")

    try check(session.listeningReceiver?.physicalIdentity == a.physicalIdentity && (session.radio as AnyObject) === desk,
              "Reading phone targets must leave the Desk selection and engine intact")
    try check(session.phoneReceiverSessions[b.physicalIdentity] === route && route.owners == [owner],
              "Reading targets must retain the phone's existing route and owner")
    try check([desk, phone].allSatisfy { $0.starts == 0 && $0.stops == 0 && $0.tunes == 0 && $0.tapChanges == 0 },
              "Target resolution must not start, stop, tune, or replace an audio tap")
    print("PASS: \(assertions) production router assertions; phone B/Desk A, duplicate identities, HD context, unsupported/stopped/replay/closing states; no hardware/audio/network")
}

@_cdecl("remote_song_routing_native_main")
func remoteSongRoutingNativeMain() -> Int32 {
    MainActor.assumeIsolated {
        do { try routingChecks(); return 0 }
        catch { fputs("FAIL: \(error)\n", stderr); return 1 }
    }
}
