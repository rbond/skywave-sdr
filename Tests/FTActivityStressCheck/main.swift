import AppKit
import Combine
import SwiftUI
@testable import SkywaveSDR

private final class StressRadio: ScanRadio, @unchecked Sendable {
    var devices: [RadioDevice] = []
    var frequency: UInt32 = 94_900_000
    var mode = ReceiverMode.broadcastFM
    var running = false
    var deviceID: UInt32?
    var epoch = 0
    var frame = 0
    var gain: ReceiverGainSettings?
    func discover() {}
    func start(device: UInt32, frequency: UInt32) { deviceID = device; self.frequency = frequency; running = true }
    func stop() { running = false }
    func tune(_ frequency: UInt32) { self.frequency = frequency }
    func tune(_ frequency: UInt32, mode: ReceiverMode?) { self.frequency = frequency; if let mode { self.mode = mode } }
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { tune(frequency, mode: mode); epoch += 1; return epoch }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (frequency, mode, 0, running) }
    func setMode(_ mode: ReceiverMode) { self.mode = mode }
    func selectHDProgram(_ value: UInt32) {}
    func setScanMuted(_ value: Bool) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
    func setServiceGain(_ gain: ReceiverGainSettings?) { self.gain = gain }
    func snapshot() -> RadioSnapshot {
        frame += 1
        return RadioSnapshot(devices: devices, status: running ? "Receiving" : "Stopped", running: running,
            spectrum: running ? (0..<512).map { -85 + 12 * sin(Float($0) * 0.1) } : [], frame: frame,
            tunedFrequency: frequency, tuneEpoch: epoch, mode: mode, tunerOffset: mode.tunerOffset,
            deskGainDevice: deviceID, receiverGain: gain)
    }
}

@_cdecl("ft_activity_stress_check_main")
func ftActivityStressCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var done = false
        Task { @MainActor in
            UserDefaults.standard.setVolatileDomain(["FTReceiverSource": "SDR receiver", "HasOpenedReceiverSetup": true],
                                                    forName: UserDefaults.argumentDomain)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FTStress-\(UUID())")
            try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let suite = "FTStress-\(UUID())"
            let prefs = UserDefaults(suiteName: suite)!
            defer { prefs.removePersistentDomain(forName: suite) }
            let switchLayouts = CommandLine.arguments.contains("--switch-layout")
            if switchLayouts {
                prefs.set(ReceiverDeskLayout.classic.rawValue, forKey: ReceiverDeskLayout.preferenceKey)
                prefs.set(DigitalReceiverSource.sdr.rawValue, forKey: "FTReceiverSource")
            }
            let rtl = RadioDevice(id: 0, name: "RTL-SDR QA"), rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay QA", family: .sdrplay)
            let radio = StressRadio(), spare = StressRadio()
            radio.devices = [rtl, rsp]; spare.devices = radio.devices
            let session = RadioSession(radio: radio, preferences: prefs, pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
                                       transmissionFolder: folder.appendingPathComponent("clips"), backgroundRadio: spare)
            session.selectReceiver(rtl.id)
            precondition(session.startFTListening(frequency: 14_074_000, receiverID: rsp.id, antenna: .a) { _, _ in })
            for _ in 0..<300 where !spare.running { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(spare.running && session.assignedReceiver(for: .ftDigital) == rsp)
            let released = await session.releaseForExternalReceiver(AviationDataMode.datalink.name, receiverID: rtl.id, frequency: 137_025_000)
            precondition(released)
            let use = UUID(), port = "stress-kenwood-no-device"
            precondition(KenwoodUseMonitor.shared.begin(id: use, portID: port, owner: .kiss))
            KenwoodUseMonitor.shared.update(use, phase: .connected)
            defer { KenwoodUseMonitor.shared.end(use) }
            let graph = FTActivityGraphModel(), input = FTAudioSpectrum()!
            graph.input = input
            let stereo = (0..<9_600).flatMap { index -> [Float] in
                let x = Float(0.15 * sin(2 * Double.pi * 1_000 * Double(index) / 48_000))
                return [x, x]
            }
            let began = Date()
            for step in 0..<350 {
                input.append(stereo, endingAt: began.addingTimeInterval(Double(step - 349) * 0.2))
                graph.update(smoothing: .raw)
            }
            precondition(graph.history.count == 300 && graph.trace.bins.count == 321)
            let decodes = (0..<500).map { index in
                let grid = String(UnicodeScalar(65 + index % 18)!) + String(UnicodeScalar(65 + (index / 18) % 18)!) + "\(index % 10)\((index / 10) % 10)"
                return FTDecode(time: began.addingTimeInterval(-Double(index) * 15), mode: .ft8, frequency: 14_074_000,
                         snr: -10, audioOffset: 300 + index * 4, timingOffset: 0.1,
                         message: "CQ K\(index % 10)QA\(index) EM73",
                         details: .init(kind: .cq, station: "K\(index % 10)QA\(index)", locator: grid))
            }
            precondition(Set(decodes.map(\.id)).count == 500)
            let duplicate = FTDecode(time: decodes[0].time, mode: decodes[0].mode, frequency: decodes[0].frequency,
                snr: decodes[0].snr, audioOffset: decodes[0].audioOffset, timingOffset: decodes[0].timingOffset,
                message: decodes[0].message, details: decodes[0].details)
            precondition(duplicate.id == decodes[0].id && duplicate == decodes[0], "Caching changed deterministic decode identity")
            let host = NSHostingView(rootView: HStack(spacing: 0) {
                ReceiverSidebar().equatable()
                FTActivityView(session: session, initialDecodes: decodes, graph: graph)
            }.defaultAppStorage(switchLayouts ? prefs : .standard))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 1000),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host; host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .seconds(1))
            let initial = graph.history.last!.end
            session.updateExternalReceiverActivity(.init(state: .receiving, frequencies: [137_025_000], detail: "QA receiving"),
                                                   for: AviationDataMode.datalink.name)
            var globalRefreshes = 0, signalRefreshes = 0
            let globalObservation = session.objectWillChange.sink { globalRefreshes += 1 }
            let signalObservation = session.externalReceiverTelemetry.objectWillChange.sink { signalRefreshes += 1 }
            defer { globalObservation.cancel(); signalObservation.cancel() }
            let cpuStart = ProcessCPUSample.current(at: ProcessInfo.processInfo.systemUptime)!
            var gaps: [Double] = [], previous = ContinuousClock.now
            var lastGraphEnd = initial, graphAdvances = 0
            for tick in 0..<400 {
                if switchLayouts, tick.isMultiple(of: 100) {
                    let layout: ReceiverDeskLayout = tick.isMultiple(of: 200) ? .studio : .classic
                    let appearance: StudioAppearance = tick < 200 ? .dark : .light
                    prefs.set(appearance.rawValue, forKey: StudioAppearance.preferenceKey)
                    prefs.set(layout.rawValue, forKey: ReceiverDeskLayout.preferenceKey)
                }
                if switchLayouts, tick % 100 == 50 {
                    precondition(session.assignedReceiver(for: .ftDigital) == rsp && graph.history.count == 300,
                                 "Changing layout reset the graph or released the digital receiver")
                    if tick % 200 == 50 {
                        let expected: NSAppearance.Name = tick < 200 ? .darkAqua : .aqua
                        precondition(window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == expected)
                    }
                }
                if tick.isMultiple(of: 4) { input.append(stereo, endingAt: Date()) }
                // Deliberately stress shared session observers faster than a live decoder.
                let beforeFrame = globalRefreshes
                session.updateExternalReceiverActivity(.init(state: .receiving, frequencies: [137_025_000], detail: "QA receiving",
                    sampleRate: 2_000_000, rfOverload: tick.isMultiple(of: 2), iqClipping: tick.isMultiple(of: 3),
                    signal: .init(bins: [-80, -45, -80], frame: tick, sampleRate: 2_000_000), sharesSignal: true,
                    gain: ReceiverGainSettings(rtlManualGain: tick.isMultiple(of: 2) ? 395 : 400)),
                    for: AviationDataMode.datalink.name)
                precondition(globalRefreshes == beforeFrame, "Signal telemetry invalidated unrelated maps/windows")
                if tick.isMultiple(of: 20) {
                    session.updateUSBAPRSActivity(.init(receiverName: "TH-D74 QA", source: .kiss, isConnected: true,
                        status: "Connected", packetCount: tick / 20, kenwoodPortID: port))
                }
                try? await Task.sleep(for: .milliseconds(50))
                let now = ContinuousClock.now
                let elapsed = previous.duration(to: now).components
                gaps.append(Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18); previous = now
                if let end = graph.history.last?.end, end > lastGraphEnd { graphAdvances += 1; lastGraphEnd = end }
            }
            print("Observed \(graphAdvances) live graph advances during the telemetry stress run.")
            fflush(stdout)
            if !CommandLine.arguments.contains("--measure-only") {
                precondition(graphAdvances >= 40, "Live graph updates were starved by unrelated receiver telemetry")
            }
            graph.update(smoothing: .raw)
            precondition(graph.history.count == 300 && graph.history.last!.end > initial.addingTimeInterval(15),
                         "Full-history native UI stopped consuming live graph frames")
            precondition(session.assignedReceiver(for: .ftDigital) == rsp && session.externalReceiverReservations.first?.device == rtl)
            precondition(KenwoodUseMonitor.shared.use(for: port)?.owner == .kiss)
            let latest = session.externalReservation(for: AviationDataMode.datalink.name)!.activity!
            precondition(signalRefreshes == 400 && latest.signal?.frame == 399 && latest.gain?.rtlManualGain == 400
                         && latest.rfOverload == false && latest.iqClipping == true,
                         "Isolating signal updates left shared receiver readouts stale")
            let cpuEnd = ProcessCPUSample.current(at: ProcessInfo.processInfo.systemUptime)!
            let sorted = gaps.sorted()
            let outcome = CommandLine.arguments.contains("--measure-only") ? "MEASURE" : "PASS"
            print(String(format: "\(outcome): full native Digital Modes window with 500 decodes, 300 waterfall rows, live graph/audio, 20 Hz external telemetry, APRS status and sidebar; UI tick p95 %.0f ms, max %.0f ms, process CPU %.2f cores", sorted[Int(Double(sorted.count - 1) * 0.95)] * 1000, sorted.last! * 1000, cpuEnd.cores(since: cpuStart)!))
            graph.resmooth(.smoother); precondition(graph.trace.bins.count == 321)
            graph.reset(); precondition(graph.history.isEmpty && graph.trace.bins.isEmpty)
            graph.input = nil; session.updateUSBAPRSActivity(nil)
            let beforeState = globalRefreshes
            session.updateExternalReceiverActivity(.init(state: .stopping, frequencies: [137_025_000], detail: "Stopping"),
                                                   for: AviationDataMode.datalink.name)
            precondition(globalRefreshes > beforeState && session.externalReceiverActivity?.state == .stopping)
            session.restoreAfterExternalReceiver(AviationDataMode.datalink.name); session.stopFTListening()
            session.updateExternalReceiverActivity(latest, for: AviationDataMode.datalink.name)
            precondition(session.externalReceiverTelemetry.activities[AviationDataMode.datalink.name] == nil,
                         "Late telemetry recreated a released receiver")
            print("PASS: 400 changing signal/gain/overload updates stayed out of global session publications; live readouts, state transitions, release and late-update rejection remain correct")
            window.contentView = nil; window.close()
            done = true
        }
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
