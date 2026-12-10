import AppKit
import Combine
import Foundation

enum KenwoodDeskConnection: String, CaseIterable, Identifiable {
    case usb = "USB", bluetooth = "Kenwood Bluetooth"
    var id: Self { self }
}

extension RadioSession {
    func remoteAPRSSnapshot() -> RemoteAPRSState {
        if kenwoodBluetoothAPRS.relaySelected && !kenwoodRemoteAPRS.serial.isRunning { return kenwoodBluetoothAPRS.remoteSnapshot() }
        return kenwoodRemoteAPRS.snapshot()
    }
}

struct MacKenwoodBluetoothActivity: Equatable {
    let name: String
    let connected: Bool
    let phase: String
    let status: String
    let packets: Int
    let stations: Int
    let settings: PacketRadioSettings?
}

/// App-owned connection shared by Desk and APRS Map; neither window owns its lifetime.
@MainActor final class MacKenwoodBluetoothAPRS: ObservableObject {
    let link: BBLinkAPRSSession
    @Published private(set) var ending = false
    @Published private(set) var problem: String?
    var onActivity: ((MacKenwoodBluetoothActivity?) -> Void)?
    let ownership: KenwoodUseMonitor
    private let preferences: UserDefaults
    private var reservation: UUID?
    private var observers: Set<AnyCancellable> = []
    private var stopTask: Task<Void, Never>?
    private var remoteRevision = 0
    private var remoteRate = -1
    private var remoteHealth: APRSConnectionHealth?

    init(link: BBLinkAPRSSession? = nil, preferences: UserDefaults = .standard,
         ownership: KenwoodUseMonitor? = nil, observesSleep: Bool = true, watchlist: APRSWatchlist? = nil) {
        self.link = link ?? BBLinkAPRSSession(transport: KenwoodBluetoothTransport(diagnostic: {
            SkywaveLog.event(.receiver, $0)
        }), preferences: preferences, watchlist: watchlist)
        self.ownership = ownership ?? .shared
        self.preferences = preferences
        if preferences.string(forKey: "KenwoodDeskConnection") == "B.B. Link Bluetooth" {
            preferences.set(KenwoodDeskConnection.bluetooth.rawValue, forKey: "KenwoodDeskConnection")
        }
        if preferences.string(forKey: "aprsInputSource") == "bbLink" {
            preferences.set(APRSInputSource.kenwoodBluetooth.rawValue, forKey: "aprsInputSource")
        }
        self.link.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in self?.synchronize() }.store(in: &observers)
        self.ownership.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &observers)
        if observesSleep {
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification).sink { [weak self] _ in
                self?.stop(reason: "Mac sleep ended Kenwood Bluetooth APRS. Connect again when ready.")
            }.store(in: &observers)
        }
    }

    var active: Bool { link.running || link.stopping || link.reconnecting || ending }
    var connectionIssue: String? { problem ?? (active ? nil : startBlocker) }
    var startBlocker: String? {
        if link.devices.contains(where: { blocker(for: $0) == nil }) { return nil }
        return blocker(for: link.devices.first)
    }
    func blocker(for device: BBLinkDevice?) -> String? {
        ownership.startBlocker(for: "kenwood-bluetooth:\(device?.id.uuidString ?? "unresolved")", excluding: reservation)
    }
    var activity: MacKenwoodBluetoothActivity? {
        guard active else { return nil }
        return .init(name: link.adapterName, connected: link.radioConnected && !ending && !link.stopping,
            phase: ending || link.stopping ? "Stopping" : link.configuringRadio ? "Packet Setup" : link.radioConnected && !link.checkingRadio ? "Connected" : "Connecting",
            status: link.status, packets: link.packetCount, stations: link.history.stations.count, settings: link.packetSettings)
    }

    func scan() { guard !active else { return }; problem = nil; link.setForeground(true); link.scan() }
    func connect(_ device: BBLinkDevice, allowTransmit: Bool) {
        guard !active else { return }
        if let blocker = blocker(for: device) { problem = blocker; return }
        let id = UUID()
        guard ownership.begin(id: id, portID: "kenwood-bluetooth:\(device.id)", owner: .bluetoothAPRS,
                              stop: { [weak self] in self?.stop() }) else {
            problem = "Kenwood is busy. Stop its current session before connecting Kenwood Bluetooth."; return
        }
        reservation = id; problem = nil
        link.setForeground(true); link.connect(device, allowTransmit: allowTransmit)
        if link.running {
            preferences.set(KenwoodDeskConnection.bluetooth.rawValue, forKey: "KenwoodDeskConnection")
            preferences.set(APRSInputSource.kenwoodBluetooth.rawValue, forKey: "aprsInputSource")
        }
        synchronize()
    }

    func stop(reason: String = "Kenwood Bluetooth APRS stopped. Connect again when ready.") {
        guard stopTask == nil else { return }
        if link.configuringRadio {
            ending = true; link.setForeground(false); synchronize()
            stopTask = Task { [weak self] in
                guard let self else { return }
                let deadline = ContinuousClock.now.advanced(by: .seconds(8))
                while self.link.configuringRadio, ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(25))
                }
                self.link.stop(reason: reason); self.ending = false; self.stopTask = nil; self.synchronize()
            }
        } else {
            link.stop(reason: reason); synchronize()
        }
    }

    private func synchronize() {
        for device in link.devices {
            _ = try? ownership.registry.registerKenwood(RadioConnectionIdentity.kenwoodPort("kenwood-bluetooth:\(device.id)"))
        }
        remoteRevision &+= 1
        if let reservation {
            if active {
                ownership.update(reservation, phase: ending || link.stopping ? .stopping : link.radioConnected ? .connected : .starting)
                ownership.setDetail(reservation, link.status)
            } else { ownership.end(reservation); self.reservation = nil }
        }
        onActivity?(activity)
        objectWillChange.send()
    }

    /// Read-only relay over the existing authenticated Mac/phone connection.
    func remoteSnapshot() -> RemoteAPRSState {
        let health = link.connectionHealth
        if remoteHealth != health { remoteHealth = health; remoteRevision &+= 1 }
        let rate = link.packetsPerMinute(at: .now)
        if remoteRate != rate { remoteRate = rate; remoteRevision &+= 1 }
        let bound = KenwoodRemoteAPRS.bounded
        let stations = link.history.stations.values.sorted { $0.packet.time > $1.packet.time }.prefix(80).map { station in
            RemoteAPRSStation(id: bound(station.id, 80), source: bound(station.packet.source, 40), heardAt: station.packet.time,
                latitude: station.position?.latitude, longitude: station.position?.longitude, positionAt: station.positionAt,
                detail: bound(station.packet.body, 256), weather: bound(station.weatherSummary, 160),
                trail: station.trail.suffix(8).map { .init(latitude: $0.position.latitude, longitude: $0.position.longitude, time: $0.time, receivedVia: $0.receivedVia, symbol: $0.symbol) },
                reception: APRSReceptionHeader(packet: station.packet).portable, receivedVia: station.packet.receivedVia,
                lastRFHeardAt: station.lastRFHeardAt, lastInternetHeardAt: station.lastInternetHeardAt,
                positionReceivedVia: station.positionReceivedVia,
                positionObservations: station.latestPositions?.map { .init(latitude: $0.position.latitude, longitude: $0.position.longitude, time: $0.time, receivedVia: $0.receivedVia, symbol: $0.symbol) }, positionSymbol: station.positionSymbol)
        }.filter(\.valid)
        let packets = link.history.recent.prefix(60).map { packet in
            RemoteAPRSPacket(id: packet.id, time: packet.time, source: bound(packet.source, 40),
                line: bound("\(packet.source)>\(packet.destination)\(packet.path.map { "," + $0 }.joined()):\(packet.body)", 512),
                message: APRSMessage.parse(packet).map { bound("\($0.source) → \($0.addressee): \($0.text)", 256) },
                reception: APRSReceptionHeader(packet: packet).portable, dataBody: APRSDataDecoder.portableBody(packet), receivedVia: packet.receivedVia, reportedSymbol: packet.symbol)
        }
        let service = RemoteAPRSServiceState(running: active, canStart: false, canStop: false, portName: "Kenwood Bluetooth · Mac",
            startBlocker: "This phone views the Mac's Bluetooth session. Connect, stop and transmit on the Mac.", transmitEnabled: false)
        let connection = link.packetSettings.map { settings in
            RemoteAPRSPacketConnection(id: link.activitySessionID, band: settings.band, frequency: settings.selected.frequency,
                bitsPerSecond: settings.bitsPerSecond, power: nil, verifiedAt: settings.readAt, kiss: true)
        }
        // USB revisions are nonnegative; a separate range also keeps older phone caches coherent.
        return RemoteAPRSState(revision: -(remoteRevision + 1), receiver: "Kenwood Bluetooth · Through Mac",
            status: bound(link.status, 512), connected: link.radioConnected, callsign: bound(link.callsign, 40), path: bound(link.path, 160),
            beaconBlocker: "Bluetooth relay is read-only. Review transmissions on the Mac.", stations: stations, packets: packets,
            service: service, packetConnection: connection, origin: "kenwoodBluetooth", packetsPerMinute: rate,
            connectionHealth: health,
            sentBeaconHistory: RemoteAPRSSentBeaconHistory(store: link.sentBeaconHistory,
                sourceLabel: bound("\(link.adapterName) · Bluetooth KISS", 160), origin: "kenwoodBluetooth"))
            .boundingReceptionMetadata()
    }
    var relaySelected: Bool { active || preferences.string(forKey: "aprsInputSource") == APRSInputSource.kenwoodBluetooth.rawValue }
}
