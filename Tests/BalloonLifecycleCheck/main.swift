import Foundation
import Darwin
@testable import SkywaveSDR

private struct FixtureBackend: IQReceiverBackend {
    let device = RadioDevice(id: 0, name: "Fixture RTL-SDR", family: .rtlSDR,
                             identity: "balloon-lifecycle-fixture")
    func discover() throws -> [RadioDevice] { [device] }
    func open(device: UInt32, antenna: ReceiverAntenna) throws -> any IQReceiverConnection {
        preconditionFailure("The helper-pipeline test must never open hardware or an I/Q driver")
    }
    func rtlDeviceIndex(for id: UInt32) throws -> UInt32 {
        precondition(id == device.id)
        return 0
    }
}

private struct FixtureFailure: Error, CustomStringConvertible {
    let description: String
}

@MainActor private func wait(_ reason: String, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
        guard ContinuousClock.now < deadline else { throw FixtureFailure(description: reason) }
        try await Task.sleep(for: .milliseconds(10))
    }
}

private func helper(_ root: URL, name: String, body: String) throws -> URL {
    let url = root.appendingPathComponent(name)
    let pidPath = root.appendingPathComponent(name + ".pid").path
    let pidLiteral = String(data: try JSONSerialization.data(withJSONObject: [pidPath]), encoding: .utf8)!
    let script = "#!/usr/bin/python3\nimport os,sys,time,json\n" +
        "with open(json.loads('" + pidLiteral + "')[0], 'w') as f: f.write(str(os.getpid()))\n" + body
    try script.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

@MainActor private func runChecks() async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("Skywave-Balloon-Check-\(UUID())", isDirectory: true)
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: root) }
    let suite = "Skywave.BalloonLifecycleCheck.\(UUID())"
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let backend = FixtureBackend()
    let radio = ReceiverRadio(backend: backend, monitorAudio: false)
    radio.discover()
    try await wait("Fixture discovery failed") { radio.snapshot().devices == [backend.device] }
    let session = RadioSession(radio: radio, preferences: preferences,
        pinDatabaseURL: root.appendingPathComponent("pins.sqlite"),
        transmissionFolder: root.appendingPathComponent("clips"),
        channelActivityURL: root.appendingPathComponent("activity.sqlite"))
    let receiver = BalloonReceiver()
    defer { receiver.stopForApplicationTermination() }

    for stopExplicitly in [false, true] {
        let folder = root.appendingPathComponent(stopExplicitly ? "stop" : "eof", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let finish = folder.appendingPathComponent("finish")
        let finishLiteral = String(data: try JSONSerialization.data(withJSONObject: [finish.path]), encoding: .utf8)!
        let tuner = try helper(folder, name: "tuner", body: """
        # More than pipe capacity: telemetry cannot proceed unless stderr drains concurrently.
        payload = b'x' * 524288 + b'\\nfixture final diagnostic\\n'
        while payload:
            payload = payload[os.write(2, payload):]
        os.write(1, b'iq')
        while not os.path.exists(json.loads('\(finishLiteral)')[0]): time.sleep(0.01)
        """)
        let demodulator = try helper(folder, name: "demodulator", body: """
        while True:
            data = os.read(0, 4096)
            if not data: break
            os.write(1, data)
        """)
        let decoder = try helper(folder, name: "decoder", body: """
        if os.read(0, 1):
            report = {"type":"RS41","id":"FIXTURE", "datetime":"2026-12-10T12:00:00Z", "lat":35.0,"lon":-79.0,"alt":1000,"frame":\(stopExplicitly ? 2 : 1)}
            os.write(1, (json.dumps(report) + '\\n').encode())
        while os.read(0, 4096): pass
        """)
        receiver.start(frequency: 403_000_000,
            tools: .init(tuner: tuner, demodulator: demodulator, decoder: decoder),
            session: session, receiverID: backend.device.id)
        try await wait("Sparse live telemetry stalled behind a full diagnostic pipe or 8 KB read") {
            receiver.tracks.values.first?.latest.frame == (stopExplicitly ? 2 : 1)
        }
        precondition(receiver.busy && session.externalReceiver(for: "Weather Balloon Tracker") == backend.device,
                     "The telemetry report arrived only after receiver teardown")
        let pids = try ["tuner", "demodulator", "decoder"].map {
            Int32(try String(contentsOf: folder.appendingPathComponent($0 + ".pid"), encoding: .utf8))!
        }
        if stopExplicitly { receiver.stop() }
        else { try Data().write(to: finish) }
        try await wait("Balloon pipeline did not finish and release its receiver") { !receiver.busy }
        precondition(session.externalReceiver(for: "Weather Balloon Tracker") == nil && session.registry.leases.isEmpty,
                     "Pipeline teardown leaked receiver ownership")
        precondition(pids.allSatisfy { kill($0, 0) == -1 && errno == ESRCH }, "Pipeline teardown left a helper running")
        if stopExplicitly {
            precondition(!receiver.failed && receiver.status == "Reception stopped.")
        } else {
            precondition(receiver.failed && receiver.status == "Balloon receiver stopped. fixture final diagnostic",
                         "The bounded diagnostic tail lost the final error line: \(receiver.status)")
        }
    }
    receiver.start(frequency: 403_000_000,
        tools: .init(tuner: root.appendingPathComponent("eof/tuner"), demodulator: root.appendingPathComponent("eof/demodulator"),
                     decoder: root.appendingPathComponent("missing")),
        session: session, receiverID: backend.device.id)
    try await wait("Failed helper launch left a diagnostic reader or reservation waiting") { !receiver.busy }
    precondition(receiver.failed && session.externalReceiver(for: "Weather Balloon Tracker") == nil && session.registry.leases.isEmpty)
    print("PASS: Balloon telemetry arrives while helpers stay open after 512 KB diagnostics; EOF and Stop reap all three helpers and release receiver ownership; bounded diagnostic tail and failed-launch cleanup.")
}

@_cdecl("balloon_lifecycle_check_main") func balloonLifecycleCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        var finished = false
        var result: Int32 = 0
        Task { @MainActor in
            do { try await runChecks() }
            catch { print("FAIL: \(error)"); result = 1 }
            finished = true
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result
    }
}
