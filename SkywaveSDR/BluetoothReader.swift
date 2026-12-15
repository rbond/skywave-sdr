import Combine
import Foundation

/// Instance identifiers keep duplicate service and characteristic UUIDs distinct.
struct BluetoothService: Identifiable {
    let id: UUID
    let uuid: String
    let characteristics: [BluetoothCharacteristic]
}

struct BluetoothCharacteristic: Identifiable {
    let id: UUID
    let uuid: String
    let readable: Bool
    let subscribable: Bool
}

enum BluetoothGATTEvent {
    case connected
    case services([BluetoothService], warning: String?)
    case subscription(UUID, active: Bool, error: String?)
    case value(UUID, Data?, error: String?)
    case ended(String?)
}

@MainActor protocol BluetoothGATTLink: AnyObject {
    var onEvent: ((BluetoothGATTEvent) -> Void)? { get set }
    func connect(_ id: UUID)
    func read(_ id: UUID)
    func subscribe(_ enabled: Bool, to id: UUID)
    func disconnect()
}

struct BluetoothPulse: Identifiable {
    let id: Int
    let time: Date
    let bpm: Int
    let segment: Int
}

struct BluetoothValueState {
    enum Request { case read, subscribe, unsubscribe }
    var pending: Request?
    var deadline: Date?
    var subscribed = false
    var error: String?
    var data: Data?
    var decoded: BluetoothDecodedValue?
    var timestamp: Date?
    var count = 0
    var pulses: [BluetoothPulse] = []

    static let historyDuration: TimeInterval = 120
    static let freshness: TimeInterval = 10

    func liveHeartRate(at now: Date) -> BluetoothHeartRate? {
        guard subscribed, pending == nil, error == nil, let timestamp,
              now.timeIntervalSince(timestamp) < Self.freshness else { return nil }
        return decoded?.heartRate
    }

    mutating func record(_ bytes: Data, uuid: String, at time: Date) {
        count += 1
        data = bytes
        decoded = BluetoothValueDecoder.decode(bytes, uuid: uuid)
        timestamp = time
        error = nil
        guard let heart = decoded?.heartRate else { return }
        let last = pulses.last
        let segment = last.map { time.timeIntervalSince($0.time) < Self.freshness ? $0.segment : count } ?? count
        pulses.append(BluetoothPulse(id: count, time: time, bpm: heart.bpm, segment: segment))
        pulses.removeAll { time.timeIntervalSince($0.time) > Self.historyDuration }
        if pulses.count > 600 { pulses.removeFirst(pulses.count - 600) }
    }
}

/// One user-selected peripheral. No restoration, logging, storage or remote forwarding.
@MainActor final class BluetoothReader: ObservableObject {
    enum Phase { case idle, connecting, discovering, ready }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var message: String?
    private(set) var device: NearbyBluetoothDevice?
    private(set) var services: [BluetoothService] = []
    private(set) var values: [UUID: BluetoothValueState] = [:]
    private var characteristics: [UUID: BluetoothCharacteristic] = [:]
    private var link: BluetoothGATTLink?
    private var deadline: Date?
    private var refresh: Task<Void, Never>?
    private let makeLink: @MainActor () -> BluetoothGATTLink
    private let clock: () -> Date
    private let registry: RadioRegistry

    init(registry: RadioRegistry = .shared, clock: @escaping () -> Date = Date.init,
         makeLink: @escaping @MainActor () -> BluetoothGATTLink = { BluetoothGATTConnection() }) {
        self.registry = registry
        self.clock = clock
        self.makeLink = makeLink
    }

    var heartMeasurement: BluetoothCharacteristic? {
        services.lazy.filter { $0.uuid == "180D" }.flatMap(\.characteristics)
            .first { $0.uuid == "2A37" && $0.subscribable }
    }

    private func inUse(_ id: UUID) -> Bool {
        registry.leases.contains {
            $0.endpointID == "ble:\(id.uuidString)" || $0.endpointID == "bb-link:\(id.uuidString.lowercased())"
        }
    }

    func checkRadioOwnership() {
        if let device, inUse(device.id) { finish("A Skywave radio session is using this device.") }
    }

    func connect(_ target: NearbyBluetoothDevice) {
        guard phase == .idle else { return }
        guard target.connectable != false else { message = "This device only broadcasts advertisements."; return }
        guard !inUse(target.id) else { message = "A Skywave radio session is using this device."; return }
        let newLink = makeLink()
        link = newLink
        device = target
        message = nil
        deadline = clock().addingTimeInterval(15)
        phase = .connecting
        newLink.onEvent = { [weak self, weak newLink] event in
            guard let self, let newLink, self.link === newLink else { return }
            self.receive(event)
        }
        newLink.connect(target.id)
    }

    func disconnect() { finish(nil) }

    private func finish(_ reason: String?) {
        let old = link
        old?.onEvent = nil
        link = nil
        refresh?.cancel()
        refresh = nil
        deadline = nil
        device = nil
        services = []
        characteristics = [:]
        values = [:]
        message = reason
        phase = .idle
        old?.disconnect()
    }

    func tick() {
        let now = clock()
        if let deadline, now >= deadline {
            finish("Bluetooth connection or discovery timed out. Check the device and scan again.")
        } else if values.values.contains(where: { ($0.deadline ?? .distantFuture) <= now }) {
            // Do not let a late callback complete a second request for the same characteristic.
            finish("The Bluetooth device stopped responding to a request. Reconnect to try again.")
        }
    }

    func read(_ id: UUID) {
        guard characteristics[id]?.readable == true, values[id]?.subscribed != true,
              begin(.read, id: id) else { return }
        link?.read(id)
    }

    func subscribe(_ enabled: Bool, to id: UUID) {
        guard characteristics[id]?.subscribable == true, (values[id]?.subscribed ?? false) != enabled,
              begin(enabled ? .subscribe : .unsubscribe, id: id) else { return }
        link?.subscribe(enabled, to: id)
    }

    private func begin(_ request: BluetoothValueState.Request, id: UUID) -> Bool {
        guard phase == .ready, values[id]?.pending == nil else { return false }
        objectWillChange.send()
        var state = values[id] ?? BluetoothValueState()
        if request == .subscribe {
            // A prior read or subscription is never evidence of a fresh stream.
            state.data = nil
            state.decoded = nil
            state.timestamp = nil
        }
        state.pending = request
        state.deadline = clock().addingTimeInterval(20)
        state.error = nil
        values[id] = state
        return true
    }

    private func receive(_ event: BluetoothGATTEvent) {
        switch event {
        case .connected:
            guard phase == .connecting else { return }
            deadline = clock().addingTimeInterval(20)
            phase = .discovering
        case let .services(found, warning):
            guard phase == .discovering else { return }
            deadline = nil
            services = found.sorted { $0.uuid == "180D" && $1.uuid != "180D" }
            characteristics = Dictionary(uniqueKeysWithValues: found.flatMap(\.characteristics).map { ($0.id, $0) })
            message = warning
            phase = .ready
            if device?.advertisesHeartRate == true {
                guard let heart = heartMeasurement else {
                    message = [warning, "No heart rate notifications found. Check that heart rate broadcasting is on."]
                        .compactMap { $0 }.joined(separator: " ")
                    return
                }
                subscribe(true, to: heart.id)
            }
        case let .subscription(id, active, error):
            guard var state = values[id], characteristics[id]?.subscribable == true else { return }
            objectWillChange.send()
            state.subscribed = active
            state.error = error
            if state.pending == .subscribe && !active && error == nil {
                state.error = "The device did not enable updates."
            }
            if state.pending != .read {
                state.pending = nil
                state.deadline = nil
            }
            values[id] = state
        case let .value(id, data, error):
            guard let item = characteristics[id], var state = values[id],
                  state.pending == .read || state.subscribed || state.pending == .subscribe else { return }
            if state.pending == .read {
                state.pending = nil
                state.deadline = nil
            }
            if error == nil, let data {
                state.record(data, uuid: item.uuid, at: clock())
            } else {
                state.error = error ?? "The device returned no value."
            }
            values[id] = state
            // Some sensors notify hundreds of times per second. Batch display updates only.
            if refresh == nil {
                refresh = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled, let self else { return }
                    self.refresh = nil
                    self.objectWillChange.send()
                }
            }
        case let .ended(reason):
            finish(reason ?? "The device disconnected.")
        }
    }
}
