import AppKit
import Foundation
@testable import SkywaveSDR

/// Strict wire gate for the optional physical diagnostic. No RF, tuning, source,
/// power, adapter configuration or pairing writes can pass this wrapper.
@MainActor private final class AdapterProbe: BBLinkTransport {
    var onEvent: ((BBLinkTransportEvent) -> Void)?
    let base = BBLinkBluetoothTransport()
    private var frames = KISSStreamDecoder()
    private var lines = KenwoodReplyFramer()
    private var recent: [UInt8] = []
    var receivedBytes = 0, packetFrames = 0, tnSignatures = 0, tnLines = 0
    var lastRejection: String?
    init() {
        base.onEvent = { [weak self] event in
            guard let self else { return }
            if case .bytes(let bytes) = event {
                receivedBytes += bytes.count
                for byte in bytes {
                    recent.append(byte); recent = Array(recent.suffix(3))
                    if recent == Array("TN ".utf8) { tnSignatures += 1 }
                }
                for line in lines.append(bytes) {
                    if line.hasPrefix("TN "), line.utf8.allSatisfy({ "TN 012,".utf8.contains($0) }) {
                        tnLines += 1; print("RX command:", line)
                    } else if line == "?" || line == "N" { lastRejection = line; print("RX command:", line) }
                }
                for frame in frames.append(bytes) {
                    if frame.command & 0x0F == 0 { packetFrames += 1 }
                    if frame.command == 6, frame.payload.first == 0x28 {
                        let version = String(decoding: frame.payload.dropFirst(), as: UTF8.self)
                        if version.utf8.allSatisfy({ "0123456789.".utf8.contains($0) }) { print("Adapter firmware:", version) }
                    }
                    if frame.command == 6, frame.payload.first == 0x7B || frame.payload.first == 0x7E {
                        print("Adapter API/capability bytes:", frame.payload.map { String(format: "%02X", $0) }.joined(separator: " "))
                    }
                }
            }
            onEvent?(event)
        }
    }
    func scan() { base.scan() }
    func connect(_ id: UUID) { base.connect(id) }
    func setForeground(_ value: Bool) { base.setForeground(value) }
    func disconnect(completion: @escaping () -> Void) { base.disconnect(completion: completion) }
    func write(_ bytes: [UInt8], completion: @escaping (Result<Void, Error>) -> Void) {
        let queries: Set<String> = ["TN", "ID", "FV", "AS", "BC", "DL", "FQ 0", "FQ 1", "MD 0", "MD 1", "VM 0", "VM 1", "FO 0", "FO 1", "MR 0", "MR 1", "TN 2,0", "TN 2,1"]
        let text = bytes.last == 13 ? String(decoding: bytes.dropLast(), as: UTF8.self) : ""
        let hardware = [UInt8(0xF1), 0x28, 0x7B, 0x7E].contains { bytes == BBLinkProtocol.query($0) }
        guard bytes == [0xC0, 0xFF, 0xC0] || hardware || queries.contains(text) else {
            print("BLOCKED unsupported write, byte count:", bytes.count)
            completion(.failure(APRSOperationError.invalid("Physical diagnostic blocked an unsupported write."))); return
        }
        print("TX:", text.isEmpty ? bytes.map { String(format: "%02X", $0) }.joined(separator: " ") : text)
        base.write(bytes) { result in
            if case .failure(let error) = result { print("TX submission failed:", error.localizedDescription) }
            completion(result)
        }
    }
}

@_cdecl("bb_link_hardware_check_main")
func bbLinkHardwareCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        setbuf(stdout, nil)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        guard CommandLine.arguments.contains("--read-settings") || CommandLine.arguments.contains("--probe-commands") else {
            print("Optional physical B.B. Link diagnostic. Prepare the radio in KISS and stop other clients, then run with --read-settings. No hardware opened.")
            return 0
        }
        var finished = false, result: Int32 = 1
        Task { @MainActor in
            let suite = "BBLinkHardware.\(UUID())", preferences = UserDefaults(suiteName: suite)!
            let probe = AdapterProbe()
            let link = BBLinkAPRSSession(transport: probe, preferences: preferences, startTimers: false)
            defer { preferences.removePersistentDomain(forName: suite); finished = true }
            print("Scanning BLE KISS service; phone must release B.B. Link first.")
            link.scan()
            let scanUntil = Date().addingTimeInterval(18)
            while link.scanning && Date() < scanUntil { try? await Task.sleep(for: .milliseconds(100)) }
            guard link.devices.count == 1 else {
                print("Expected one BLE KISS adapter; found:", link.devices.count, "Status:", link.status)
                link.stop(); return
            }
            print("Connecting to the BLE adapter, not native Kenwood Bluetooth.")
            link.connect(link.devices[0], allowTransmit: false)
            let readyUntil = Date().addingTimeInterval(20)
            while !link.radioConnected && link.running && Date() < readyUntil { try? await Task.sleep(for: .milliseconds(100)) }
            if link.radioConnected {
                print("Adapter confirms paired radio connection.")
                for command: UInt8 in [0x28, 0x7B, 0x7E] {
                    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                        probe.write(BBLinkProtocol.query(command)) { _ in done.resume() }
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
                print("Starting production Packet Setup read.")
                if CommandLine.arguments.contains("--probe-commands") {
                    var probeControl: BBLinkRadioControl?
                    var restoreBand: Int?
                    do {
                        let control = try link.beginPacketSetup()
                        probeControl = control
                        try await control.leaveKISS()
                        var band: Int?
                        for attempt in 1...4 {
                            probe.lastRejection = nil
                            do { band = try await control.dataBand(); break }
                            catch {
                                print("Read-only TN probe", attempt, error.localizedDescription)
                                guard probe.lastRejection == "?" || error.localizedDescription.hasPrefix("No TN reply") else { throw error }
                                try await Task.sleep(for: .milliseconds(500))
                            }
                        }
                        guard let band else { throw APRSOperationError.invalid("Read-only TN probes exhausted.") }
                        restoreBand = band
                        print("Read-only TN probes reached command mode on band", band)
                        let settings = try await control.readSettings()
                        try await control.resumeKISS(band: band)
                        link.completePacketSetup(settings: settings, retuned: false)
                    } catch {
                        print("Command probe result:", error.localizedDescription)
                        if let probeControl, let restoreBand {
                            do {
                                try await probeControl.recoverKISS(band: restoreBand)
                                link.completePacketSetup(settings: nil, retuned: false)
                                print("KISS restored after command probe failure.")
                            } catch { print("KISS restoration unverified; reselect KISS on the handheld:", error.localizedDescription) }
                        }
                    }
                } else {
                    await link.packetSetup.read()
                    print("Setup result:", link.packetSetup.status)
                }
                if let settings = link.packetSettings {
                    print("Verified radio:", settings.model, "firmware:", settings.firmware, "data band:", settings.band)
                    result = 0
                }
                print("Wire totals: RX bytes", probe.receivedBytes, "KISS packets", probe.packetFrames,
                      "raw TN signatures", probe.tnSignatures, "framed TN lines", probe.tnLines)
            } else { print("Radio connection unavailable:", link.status) }
            link.stop()
            let closeUntil = Date().addingTimeInterval(6)
            while link.stopping && Date() < closeUntil { try? await Task.sleep(for: .milliseconds(50)) }
            print("BLE closed:", !link.stopping, "; RF and tuning writes prohibited by diagnostic.")
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result
    }
}
