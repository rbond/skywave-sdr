import Foundation
@preconcurrency import IOBluetooth

struct KenwoodBluetoothPeer: Equatable {
    let id: UUID
    let name: String
    let address: [UInt8]

    init?(name: String, address: String) {
        let normalized = name.lowercased().filter { $0.isLetter || $0.isNumber }
        guard normalized.contains("thd74") else { return nil }
        let hex = address.filter { $0.isHexDigit }
        guard hex.count == 12, let id = UUID(uuidString: "00000000-0000-0000-0000-" + hex) else { return nil }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        for _ in 0..<6 {
            let end = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<end], radix: 16) else { return nil }
            bytes.append(byte); index = end
        }
        guard bytes.contains(where: { $0 != 0 }) else { return nil }
        self.id = id; self.name = String(name.prefix(80)); self.address = bytes
    }
}

enum KenwoodRFCOMMEvent {
    case opened, bytes([UInt8]), closed(String)
}

/// Native channel seam: tests can cover the complete packet workflow without radio access.
@MainActor protocol KenwoodRFCOMMDriver: AnyObject {
    var onEvent: ((KenwoodRFCOMMEvent) -> Void)? { get set }
    var connectionStage: String { get }
    func pairedRadios() throws -> [KenwoodBluetoothPeer]
    func open(_ peer: KenwoodBluetoothPeer)
    func write(_ bytes: [UInt8], completion: @escaping (Result<Void, Error>) -> Void)
    func close(completion: @escaping () -> Void)
}

extension KenwoodRFCOMMDriver {
    var connectionStage: String { "serial connection" }
}

/// Classic SPP/RFCOMM, not BLE. It never sends adapter hardware commands or fabricates adapter telemetry.
@MainActor final class KenwoodBluetoothTransport: BBLinkTransport {
    let usesAdapterStatus = false
    var onEvent: ((BBLinkTransportEvent) -> Void)?
    private let driver: any KenwoodRFCOMMDriver
    private let connectionTimeout: Duration
    private let writeTimeout: Duration
    private let diagnostic: (String) -> Void
    private var peers: [UUID: KenwoodBluetoothPeer] = [:]
    private var peer: KenwoodBluetoothPeer?
    private var opened = false
    private var closing = false
    private var generation = UUID()
    private var connectDeadline: Task<Void, Never>?
    private var writeDeadline: Task<Void, Never>?
    private var pending: (id: UUID, completion: (Result<Void, Error>) -> Void)?
    private var closeActions: [() -> Void] = []

    init(driver: (any KenwoodRFCOMMDriver)? = nil, connectionTimeout: Duration = .seconds(15), writeTimeout: Duration = .seconds(8),
         diagnostic: @escaping (String) -> Void = { _ in }) {
        self.driver = driver ?? NativeKenwoodRFCOMMDriver(diagnostic: diagnostic)
        self.diagnostic = diagnostic
        self.connectionTimeout = connectionTimeout; self.writeTimeout = writeTimeout
        self.driver.onEvent = { [weak self] in self?.accept($0) }
    }
    func setForeground(_ foreground: Bool) {} // Mac app focus does not govern radio reception.
    func scan() {
        guard peer == nil, !closing else { return }
        peers = [:]; onEvent?(.devices([]))
        do {
            let found = try driver.pairedRadios()
            diagnostic("Kenwood Bluetooth: paired-radio refresh found \(found.count) supported radios.")
            peers = Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) })
            onEvent?(.devices(found.map { .init(id: $0.id, name: $0.name) }))
            onEvent?(.scanStopped(found.isEmpty
                ? "Pair the TH-D74 in macOS System Settings → Bluetooth, allow Skywave Bluetooth access, then refresh paired radios."
                : "Select your paired Kenwood. Stop B.B. Link or other radio Bluetooth apps before connecting."))
        } catch {
            diagnostic("Kenwood Bluetooth: paired-radio refresh failed (\((error as NSError).code)).")
            onEvent?(.scanStopped(error.localizedDescription))
        }
    }
    func connect(_ id: UUID) {
        guard peer == nil, !closing, let found = peers[id] else {
            onEvent?(.closed("The Kenwood is unavailable or still disconnecting. Refresh paired radios and try again.")); return
        }
        generation = UUID(); peer = found
        diagnostic("Kenwood Bluetooth: connection requested.")
        let token = generation
        connectDeadline = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.connectionTimeout)
            guard !Task.isCancelled, self.generation == token, !self.opened else { return }
            self.diagnostic("Kenwood Bluetooth: timed out during \(self.driver.connectionStage).")
            self.onEvent?(.closed("Kenwood Bluetooth timed out during \(self.driver.connectionStage). Wake the radio and disconnect B.B. Link before trying again."))
        }
        driver.open(found)
    }
    func disconnect(completion: @escaping () -> Void) {
        closeActions.append(completion)
        guard !closing else { return }
        closing = true; generation = UUID(); connectDeadline?.cancel(); connectDeadline = nil
        diagnostic("Kenwood Bluetooth: disconnect requested.")
        writeDeadline?.cancel(); writeDeadline = nil; opened = false
        let write = pending; pending = nil
        write?.completion(.failure(APRSOperationError.invalid("Kenwood Bluetooth disconnected. Submission is uncertain and will not be retried.")))
        driver.close { [weak self] in
            guard let self else { return }
            self.peer = nil; self.closing = false
            self.diagnostic("Kenwood Bluetooth: disconnect completed.")
            let actions = self.closeActions; self.closeActions = []
            actions.forEach { $0() }
        }
    }
    func write(_ bytes: [UInt8], completion: @escaping (Result<Void, Error>) -> Void) {
        guard opened, !closing, pending == nil, !bytes.isEmpty, bytes.count <= 2_048 else {
            completion(.failure(APRSOperationError.invalid("Kenwood Bluetooth is unavailable, busy, or the write is too large."))); return
        }
        let id = UUID(); pending = (id, completion)
        writeDeadline = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.writeTimeout)
            guard !Task.isCancelled, self.pending?.id == id else { return }
            self.finishWrite(.failure(APRSOperationError.invalid("Kenwood Bluetooth write timed out; delivery is uncertain. No automatic retry.")), id: id)
            self.onEvent?(.closed("Kenwood Bluetooth write timed out. Connect again explicitly; no packet was retried."))
        }
        driver.write(bytes) { [weak self] in self?.finishWrite($0, id: id) }
    }
    private func finishWrite(_ result: Result<Void, Error>, id: UUID) {
        guard let pending, pending.id == id else { return }
        self.pending = nil; writeDeadline?.cancel(); writeDeadline = nil
        pending.completion(result)
    }
    private func accept(_ event: KenwoodRFCOMMEvent) {
        guard peer != nil, !closing else { return }
        switch event {
        case .opened:
            guard !opened, let peer else { return }
            diagnostic("Kenwood Bluetooth: serial connection ready for packets.")
            opened = true; connectDeadline?.cancel(); connectDeadline = nil
            onEvent?(.radioOpened(name: peer.name, address: peer.address))
        case .bytes(let bytes): if opened { onEvent?(.bytes(bytes)) }
        case .closed(let reason): onEvent?(.closed(reason))
        }
    }
}

/// ObjC callback data is copied before hopping to the main actor. The SDK can deliver on another run loop.
private final class RFCOMMCallback: @unchecked Sendable {
    enum Value { case opened(IOBluetoothRFCOMMChannel?, IOReturn), data(IOBluetoothRFCOMMChannel?, [UInt8]), closed(IOBluetoothRFCOMMChannel?), written(IOBluetoothRFCOMMChannel?, UInt, IOReturn), flow(IOBluetoothRFCOMMChannel?) }
    let value: Value
    init(_ value: Value) { self.value = value }
}

private final class RFCOMMDelegate: NSObject, IOBluetoothRFCOMMChannelDelegate, @unchecked Sendable {
    let id: UUID
    let deliver: @MainActor @Sendable (UUID, RFCOMMCallback) -> Void
    init(id: UUID, deliver: @escaping @MainActor @Sendable (UUID, RFCOMMCallback) -> Void) { self.id = id; self.deliver = deliver }
    private func send(_ callback: RFCOMMCallback) { Task { @MainActor [id, deliver] in deliver(id, callback) } }
    func rfcommChannelOpenComplete(_ channel: IOBluetoothRFCOMMChannel!, status: IOReturn) { send(.init(.opened(channel, status))) }
    func rfcommChannelData(_ channel: IOBluetoothRFCOMMChannel!, data pointer: UnsafeMutableRawPointer!, length: Int) {
        guard let pointer, length > 0, length <= 65_536 else { return }
        send(.init(.data(channel, Array(UnsafeRawBufferPointer(start: pointer, count: length)))))
    }
    func rfcommChannelClosed(_ channel: IOBluetoothRFCOMMChannel!) { send(.init(.closed(channel))) }
    func rfcommChannelWriteComplete(_ channel: IOBluetoothRFCOMMChannel!, refcon: UnsafeMutableRawPointer!, status: IOReturn) {
        send(.init(.written(channel, UInt(bitPattern: refcon), status)))
    }
    func rfcommChannelFlowControlChanged(_ channel: IOBluetoothRFCOMMChannel!) { send(.init(.flow(channel))) }
    func rfcommChannelQueueSpaceAvailable(_ channel: IOBluetoothRFCOMMChannel!) { send(.init(.flow(channel))) }
}

/// macOS may update services without ever calling sdpQueryComplete. Observe the
/// actual advertised record instead. The transport owns the overall deadline;
/// cancellation prevents late service metadata from opening a stopped session.
@MainActor final class KenwoodSPPDiscovery {
    private let interval: Duration
    private var polling: Task<Void, Never>?
    private var generation = UUID()
    init(interval: Duration = .milliseconds(200)) { self.interval = interval }
    func cancel() { generation = UUID(); polling?.cancel(); polling = nil }
    func start(readChannel: @escaping () -> BluetoothRFCOMMChannelID?, query: () -> IOReturn,
               completion: @escaping (Result<BluetoothRFCOMMChannelID, NSError>) -> Void) {
        cancel()
        let token = generation
        if let channel = readChannel(), channel > 0 { completion(.success(channel)); return }
        let status = query()
        guard generation == token else { return }
        guard status == kIOReturnSuccess else {
            completion(.failure(NSError(domain: "KenwoodSPPDiscovery", code: Int(status)))); return
        }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.generation == token else { return }
                if let channel = readChannel(), channel > 0 {
                    self.polling = nil; completion(.success(channel)); return
                }
                try? await Task.sleep(for: self.interval)
            }
        }
    }
}

@MainActor final class NativeKenwoodRFCOMMDriver: KenwoodRFCOMMDriver {
    var onEvent: ((KenwoodRFCOMMEvent) -> Void)?
    private(set) var connectionStage = "serial connection"
    private let diagnostic: (String) -> Void
    init(diagnostic: @escaping (String) -> Void = { _ in }) { self.diagnostic = diagnostic }
    @MainActor private final class Attempt {
        let id = UUID()
        let device: IOBluetoothDevice
        var delegate: RFCOMMDelegate!
        var channel: IOBluetoothRFCOMMChannel?
        let discovery = KenwoodSPPDiscovery()
        var serialOpenStarted = false
        var openPending = false
        var closeDeadline: Task<Void, Never>?
        var receivedData = false
        var opened = false
        var closing = false
        var chunk: NSMutableData?
        var chunkTag: UInt = 0
        init(device: IOBluetoothDevice) { self.device = device }
    }
    private var devices: [UUID: IOBluetoothDevice] = [:]
    private var attempt: Attempt?
    // Keep callback targets/buffers alive after cancellation; never replay a late callback into a new session.
    private var retired: [UUID: Attempt] = [:]
    private var nextTag: UInt = 0
    private var write: (bytes: [UInt8], offset: Int, completion: (Result<Void, Error>) -> Void)?
    private var closeActions: [() -> Void] = []
    private var spp: IOBluetoothSDPUUID { IOBluetoothSDPUUID.uuid16(0x1101) }

    func pairedRadios() throws -> [KenwoodBluetoothPeer] {
        devices = [:]
        guard let controller = IOBluetoothHostController.default(), controller.powerState.rawValue == 1 else {
            throw APRSOperationError.invalid("Turn on the Mac's built-in Bluetooth and allow Skywave Bluetooth access.")
        }
        var result: [KenwoodBluetoothPeer] = []
        for device in IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [] {
            guard device.isPaired(), let name = device.name, let address = device.addressString,
                  let peer = KenwoodBluetoothPeer(name: name, address: address), devices[peer.id] == nil else { continue }
            devices[peer.id] = device; result.append(peer)
        }
        return result.sorted { $0.name < $1.name }
    }
    func open(_ peer: KenwoodBluetoothPeer) {
        guard attempt == nil, retired.count < 8, let device = devices[peer.id], device.isPaired() else {
            onEvent?(.closed("Kenwood is not paired, still disconnecting, or previous Bluetooth callbacks have not finished. Refresh paired radios; restart Skywave if necessary.")); return
        }
        let context = Attempt(device: device)
        context.delegate = RFCOMMDelegate(id: context.id) { [weak self] in self?.accept(id: $0, callback: $1) }
        attempt = context
        // A paired device normally already has an OS-owned service record. Refreshing it first
        // can return success without ever delivering an SDP callback on current macOS.
        // Use the advertised cached channel, never a guessed/hard-coded channel number.
        if let channelID = serialChannel(for: device) {
            diagnostic("Kenwood Bluetooth: using cached paired SPP service.")
            openSerial(context, channelID: channelID)
            return
        }
        connectionStage = "serial-service discovery"
        diagnostic("Kenwood Bluetooth: no cached SPP service; requesting all advertised services.")
        context.discovery.start(readChannel: { [weak self, weak context] in
            guard let self, let context, self.attempt === context, !context.closing else { return nil }
            return self.serialChannel(for: context.device)
        }, query: {
            // Apple's documented nil-target form needs no callback lifetime or
            // quarantine. The full query also refreshes an empty paired cache.
            let status = device.performSDPQuery(nil)
            diagnostic("Kenwood Bluetooth: full SDP request returned \(status); watching advertised service records.")
            return status
        }, completion: { [weak self, weak context] result in
            guard let self, let context, self.attempt === context, !context.closing else { return }
            switch result {
            case .success(let channelID):
                self.diagnostic("Kenwood Bluetooth: advertised SPP service became available.")
                self.openSerial(context, channelID: channelID)
            case .failure(let error): self.fail("Could not query the Kenwood Bluetooth serial service (\(error.code)).")
            }
        })
    }
    private func serialChannel(for device: IOBluetoothDevice) -> BluetoothRFCOMMChannelID? {
        guard let record = device.getServiceRecord(for: spp) else { return nil }
        var channelID: BluetoothRFCOMMChannelID = 0
        guard record.getRFCOMMChannelID(&channelID) == kIOReturnSuccess, channelID > 0 else { return nil }
        return channelID
    }
    private func openSerial(_ context: Attempt, channelID: BluetoothRFCOMMChannelID) {
        guard attempt === context, !context.closing, !context.serialOpenStarted else { return }
        context.discovery.cancel()
        context.serialOpenStarted = true
        context.openPending = true
        connectionStage = "serial-channel opening"
        diagnostic("Kenwood Bluetooth: opening advertised RFCOMM channel \(channelID).")
        var channel: IOBluetoothRFCOMMChannel?
        let status = context.device.openRFCOMMChannelAsync(&channel, withChannelID: channelID, delegate: context.delegate)
        context.channel = channel
        diagnostic("Kenwood Bluetooth: RFCOMM open request returned \(status).")
        if status != kIOReturnSuccess { context.openPending = false; fail("Could not open Kenwood Bluetooth serial (\(status)).") }
    }
    func write(_ bytes: [UInt8], completion: @escaping (Result<Void, Error>) -> Void) {
        guard let context = attempt, context.opened, !context.closing, write == nil else {
            completion(.failure(APRSOperationError.invalid("The native Kenwood serial channel is unavailable or busy."))); return
        }
        write = (bytes, 0, completion); pump()
    }
    private func pump() {
        guard let context = attempt, !context.closing, context.chunk == nil, let channel = context.channel,
              var pending = write, !channel.isTransmissionPaused() else { return }
        guard channel.isOpen(), channel.getMTU() > 0 else { fail("Kenwood Bluetooth serial channel closed during submission."); return }
        if pending.offset == pending.bytes.count {
            write = nil; pending.completion(.success(())); return
        }
        let end = min(pending.bytes.count, pending.offset + Int(channel.getMTU()))
        let chunk = NSMutableData(data: Data(pending.bytes[pending.offset..<end]))
        nextTag &+= 1; if nextTag == 0 { nextTag = 1 }
        context.chunk = chunk; context.chunkTag = nextTag
        pending.offset = end; write = pending
        let status = channel.writeAsync(chunk.mutableBytes, length: UInt16(chunk.length), refcon: UnsafeMutableRawPointer(bitPattern: nextTag))
        if status != kIOReturnSuccess { context.chunk = nil; fail("Kenwood Bluetooth submission failed (\(status)); delivery is uncertain. No retry.") }
    }
    func close(completion: @escaping () -> Void) {
        closeActions.append(completion)
        guard let context = attempt else { finishClose(); return }
        guard !context.closing else { return }
        context.closing = true
        context.discovery.cancel()
        let pending = write; write = nil
        pending?.completion(.failure(APRSOperationError.invalid("Kenwood Bluetooth closed before submission completed. No retry.")))
        if let channel = context.channel {
            let status = channel.close()
            diagnostic("Kenwood Bluetooth: RFCOMM close request returned \(status).")
            if context.opened && !channel.isOpen() { finishClose() }
            else if context.openPending {
                // macOS can omit both open/close callbacks when an async open is
                // canceled before completion. Quarantine that write-disabled attempt
                // after a short grace period; never detach its live callback target.
                let id = context.id
                context.closeDeadline = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, let self, let pending = self.attempt,
                          pending.id == id, pending.closing, !pending.opened else { return }
                    self.diagnostic("Kenwood Bluetooth: canceled pending open retired; late callbacks remain isolated.")
                    self.finishClose()
                }
            }
        } else { finishClose() }
    }
    private func finishClose() {
        if let context = attempt {
            context.discovery.cancel()
            context.closeDeadline?.cancel(); context.closeDeadline = nil
            if context.openPending || context.chunk != nil { retired[context.id] = context }
            else { _ = context.channel?.setDelegate(nil) }
        }
        attempt = nil
        let actions = closeActions; closeActions = []; actions.forEach { $0() }
    }
    private func fail(_ message: String) {
        // All driver failure messages are fixed text plus numeric SDK codes, never radio data.
        diagnostic("Kenwood Bluetooth: \(message)")
        let pending = write; write = nil
        pending?.completion(.failure(APRSOperationError.invalid(message)))
        onEvent?(.closed(message))
    }
    private func accept(id: UUID, callback: RFCOMMCallback) {
        guard let context = attempt, context.id == id else {
            if let old = retired[id] {
                switch callback.value {
                case .written(_, let tag, _): if old.chunkTag == tag { old.chunk = nil }
                case .opened(let channel, _): old.openPending = false; _ = channel?.close(); _ = channel?.setDelegate(nil)
                case .closed(let channel): if channel === old.channel { old.openPending = false }
                default: break
                }
                if !old.openPending && old.chunk == nil { _ = old.channel?.setDelegate(nil); retired[id] = nil }
            } else if case .opened(let channel, _) = callback.value { _ = channel?.close(); _ = channel?.setDelegate(nil) }
            return
        }
        switch callback.value {
        case .opened(let channel, let status):
            guard channel === context.channel else { _ = channel?.close(); return }
            context.openPending = false
            diagnostic("Kenwood Bluetooth: RFCOMM open callback returned \(status).")
            guard status == kIOReturnSuccess else {
                let wasClosing = context.closing; finishClose()
                if !wasClosing { onEvent?(.closed("Kenwood Bluetooth serial connection failed (\(status)). Pair the radio with this Mac and try again.")) }
                return
            }
            context.opened = true
            connectionStage = "connected"
            if context.closing { _ = channel?.close(); if channel?.isOpen() == false { finishClose() } }
            else { onEvent?(.opened) }
        case .data(let channel, let bytes):
            if channel === context.channel && context.opened && !context.closing {
                if !context.receivedData {
                    context.receivedData = true
                    diagnostic("Kenwood Bluetooth: first serial data received.")
                }
                onEvent?(.bytes(bytes))
            }
        case .written(let channel, let tag, let status):
            guard channel === context.channel, context.chunkTag == tag else { return }
            context.chunk = nil
            if !context.closing {
                if status == kIOReturnSuccess { pump() }
                else { fail("Kenwood Bluetooth write failed (\(status)); submission is uncertain. No retry.") }
            }
        case .flow(let channel): if channel === context.channel { pump() }
        case .closed(let channel):
            guard channel === context.channel else { return }
            diagnostic("Kenwood Bluetooth: RFCOMM channel closed.")
            let wasClosing = context.closing
            let pending = write; write = nil
            finishClose()
            pending?.completion(.failure(APRSOperationError.invalid("The Kenwood Bluetooth serial channel disconnected. No retry.")))
            if !wasClosing { onEvent?(.closed("Kenwood Bluetooth disconnected. Reconnect explicitly; no packet will be retried.")) }
        }
    }
}
