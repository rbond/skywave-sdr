import AppKit
import Combine
import Foundation

/// Receive-only NMEA over the same native SPP driver as APRS. No radio writes,
/// mode changes, position persistence, packet retries or automatic reconnection.
@MainActor final class KenwoodBluetoothGPS: ObservableObject {
    @Published private(set) var devices: [BBLinkDevice] = []
    @Published private(set) var active = false
    @Published private(set) var stopping = false
    @Published private(set) var connected = false
    @Published private(set) var failed = false
    @Published private(set) var status = "Refresh paired radios to choose your TH-D74."
    @Published private(set) var sentenceCount = 0
    var onUpdate: (([String], KenwoodGPSFix?) -> Void)?
    var onState: (() -> Void)?
    private let transport: any BBLinkTransport
    private let ownership: KenwoodUseMonitor
    private let now: () -> Date
    private var reservation: UUID?
    private var timer: Task<Void, Never>?
    private var sleepObserver: AnyCancellable?
    private var framer = KenwoodReplyFramer()
    private var decoder = KenwoodGPSDecoder()
    private var pending: [String] = []
    private var lastSentenceAt: Date?

    init(transport: (any BBLinkTransport)? = nil, ownership: KenwoodUseMonitor? = nil,
         now: @escaping () -> Date = Date.init, observesSleep: Bool = true) {
        self.transport = transport ?? KenwoodBluetoothTransport(diagnostic: { SkywaveLog.event(.receiver, $0) })
        self.ownership = ownership ?? .shared
        self.now = now
        self.transport.onEvent = { [weak self] in self?.accept($0) }
        if observesSleep {
            sleepObserver = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
                .sink { [weak self] _ in self?.stop(reason: "Mac sleep ended Kenwood Bluetooth GPS. Start Listening again when ready.") }
        }
    }

    var startBlocker: String? {
        if devices.contains(where: { blocker(for: $0.id) == nil }) { return nil }
        return blocker(for: devices.first?.id)
    }
    func blocker(for id: UUID?) -> String? {
        ownership.startBlocker(for: "kenwood-bluetooth-gps:\(id?.uuidString ?? "unresolved")", excluding: reservation)
    }

    func refresh() { guard !active else { return }; transport.scan() }

    func start(_ id: UUID) {
        guard !active else { return }
        if let blocker = blocker(for: id) { status = blocker; failed = true; onState?(); return }
        guard devices.contains(where: { $0.id == id }) else {
            status = "Select a paired TH-D74. Refresh paired radios if needed."; failed = true; onState?(); return
        }
        let token = UUID()
        guard ownership.begin(id: token, portID: "kenwood-bluetooth-gps:\(id)", owner: .bluetoothGNSS,
                              stop: { [weak self] in self?.stop() }) else {
            status = "The Kenwood is in use. Stop its other session first."; failed = true; onState?(); return
        }
        reservation = token
        framer = KenwoodReplyFramer(); decoder = KenwoodGPSDecoder()
        pending = []; lastSentenceAt = nil; sentenceCount = 0
        active = true; stopping = false; connected = false; failed = false
        RadioDiagnosticEvents.shared.record(.gpsStarted, for: .kenwoodBluetooth, at: now())
        status = "Opening Kenwood Bluetooth GPS…"
        ownership.setDetail(token, status); onState?()
        transport.connect(id)
    }

    func stop(reason: String = "Kenwood Bluetooth GPS stopped. Radio settings were left unchanged.", failure: Bool = false) {
        guard active, !stopping else { return }
        RadioDiagnosticEvents.shared.record(failure ? .connectionLost : .stopped, for: .kenwoodBluetooth, at: now())
        stopping = true; connected = false; failed = failure
        timer?.cancel(); timer = nil
        ownership.update(reservation, phase: .stopping)
        status = "Closing Kenwood Bluetooth GPS…"
        if let reservation { ownership.setDetail(reservation, status) }
        onState?()
        transport.disconnect { [weak self] in
            guard let self else { return }
            self.ownership.end(self.reservation); self.reservation = nil
            self.active = false; self.stopping = false
            self.pending = []; self.decoder = KenwoodGPSDecoder()
            self.status = reason
            SkywaveLog.event(.receiver, failure ? "GNSS Lab Bluetooth input ended with an error." : "GNSS Lab Bluetooth input stopped.")
            self.onState?()
        }
    }

    private func accept(_ event: BBLinkTransportEvent) {
        switch event {
        case .devices(let devices):
            if !active { self.devices = devices }
            for device in devices { _ = try? ownership.registry.registerKenwood(RadioConnectionIdentity.kenwoodPort("kenwood-bluetooth-gps:\(device.id)")) }
        case .scanStopped(let message): if !active { status = message; onState?() }
        case .radioOpened:
            guard active, !stopping else { return }
            connected = true; ownership.update(reservation, phase: .connected)
            RadioDiagnosticEvents.shared.record(.transportOpened, for: .kenwoodBluetooth, at: now())
            tick()
            timer = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                    self?.tick()
                }
            }
        case .bytes(let bytes):
            guard active, connected, !stopping else { return }
            for line in framer.append(bytes) where Self.isNMEA(line) {
                if sentenceCount == 0 { RadioDiagnosticEvents.shared.record(.gpsData, for: .kenwoodBluetooth, at: now()) }
                decoder.consume(line, now: now())
                pending.append(line)
                if pending.count > 64 { pending.removeFirst() }
                sentenceCount += 1; lastSentenceAt = now()
            }
        case .closed(let reason): stop(reason: reason + " Start Listening again when ready.", failure: true)
        case .opened: break // This source accepts native radio channels only.
        }
    }

    func tick() {
        guard active, connected, !stopping else { return }
        let current = decoder.liveFix(now: now())
        let fresh = lastSentenceAt.map { now().timeIntervalSince($0) <= 8 } ?? false
        status = current != nil ? "Kenwood Bluetooth GPS position received · \(sentenceCount) NMEA sentences."
            : fresh ? "GPS reports received · waiting for a current fix. Give the radio a clear view of the sky."
            : "Bluetooth connected · waiting for GPS/NMEA. Leave KISS mode, enable GPS (400) and PC output (405), and set Menu 981 to Bluetooth."
        ownership.update(reservation, phase: fresh ? .receiving : .connected)
        if let reservation { ownership.setDetail(reservation, status) }
        onUpdate?(pending, current); pending.removeAll(keepingCapacity: true)
        onState?()
    }

    private static func isNMEA(_ line: String) -> Bool {
        let bytes = Array(line.utf8)
        guard bytes.count <= 256, bytes.first == 36, let star = bytes.firstIndex(of: 42),
              star >= 6, star + 3 == bytes.count,
              let checksum = UInt8(String(decoding: bytes[(star + 1)...], as: UTF8.self), radix: 16),
              bytes[1..<star].reduce(UInt8(0), ^) == checksum else { return false }
        let kind = String(decoding: bytes[1..<6], as: UTF8.self)
        return ["GPRMC", "GNRMC", "GPGGA", "GNGGA", "GPGSA", "GNGSA", "GPGSV", "GNGSV"].contains(kind)
    }
}
