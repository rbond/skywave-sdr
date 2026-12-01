import AppKit
import Combine
import Foundation

@MainActor final class DStarDataModel: ObservableObject {
    enum Phase: String { case stopped = "Stopped", connecting = "Connecting", connected = "Connected", stopping = "Stopping", failed = "Stopped · Error" }
    @Published private(set) var phase = Phase.stopped
    @Published private(set) var status = "Configure the handheld’s digital-data interface, then open a receive-only connection."
    @Published private(set) var records: [DStarDataRecord] = []
    @Published private(set) var receivedBytes = 0
    @Published private(set) var writtenBytes = 0
    @Published private(set) var lastReceivedAt: Date?
    @Published private(set) var sending = false
    @Published private(set) var sendingEnabled = false
    @Published private(set) var connectionLabel = ""
    var active: Bool { [.connecting, .connected, .stopping].contains(phase) }
    var canSend: Bool { phase == .connected && sendingEnabled && !sending }
    private let discover: @Sendable () -> [DStarDataEndpoint]
    private let connect: @Sendable (DStarDataEndpoint, Bool) throws -> any SerialPacketTransport
    private let reviewLifetime: TimeInterval
    private let requireControlAcknowledgement: Bool
    private var run: UUID?
    private var worker: Task<Void, Never>?
    private var mode = DStarDataMode.normal
    private var endpoint: DStarDataEndpoint?
    private var mailbox: DStarDataMailbox?
    private var approval: DStarDataReview?
    private var sleepObserver: NSObjectProtocol?

    init(discover: @escaping @Sendable () -> [DStarDataEndpoint] = { DStarDataEndpoint.discover() },
         connect: @escaping @Sendable (DStarDataEndpoint, Bool) throws -> any SerialPacketTransport = { try $0.open(allowSending: $1) },
         reviewLifetime: TimeInterval = 60, requireControlAcknowledgement: Bool = true) {
        self.discover = discover; self.connect = connect; self.reviewLifetime = reviewLifetime
        self.requireControlAcknowledgement = requireControlAcknowledgement
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.stop() }
        }
    }
    deinit {
        worker?.cancel()
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
    }

    var startBlocker: String? {
        blocker(for: endpoint?.id)
    }
    func blocker(for endpointID: String?) -> String? {
        if KenwoodUseMonitor.shared.isShuttingDown { return "Skywave is quitting; wait for Kenwood cleanup." }
        if let endpointID { return KenwoodUseMonitor.shared.startBlocker(for: endpointID, dataMode: true) }
        if let use = KenwoodUseMonitor.shared.uses.first { return "Stop \(use.owner.rawValue) before opening D-STAR text/data. This data session reserves the Kenwood interfaces across USB and Bluetooth." }
        return nil
    }

    func start(endpointID: String, mode: DStarDataMode, allowSending: Bool, setupConfirmed: Bool) {
        guard !active else { return }
        guard setupConfirmed else { fail("Confirm the handheld’s DV/DR data routing and station/repeater setup before opening this interface."); return }
        guard let endpoint = discover().first(where: { $0.id == endpointID }) else { fail("Select an available TH-D74 USB or paired Bluetooth serial port."); return }
        if let blocker = blocker(for: endpoint.id) { fail(blocker); return }
        let id = UUID()
        guard KenwoodUseMonitor.shared.begin(id: id, portID: endpoint.id, owner: .dstarData, stop: { [weak self] in self?.stop() }) else {
            fail(startBlocker ?? "The Kenwood is unavailable."); return
        }
        run = id; self.mode = mode; self.endpoint = endpoint
        if requireControlAcknowledgement { KenwoodUseMonitor.shared.requireDataModeAcknowledgement() }
        connectionLabel = "\(endpoint.name) · \(endpoint.kind.rawValue) · \(mode.rawValue) (set on radio)"
        sendingEnabled = allowSending; sending = false; approval = nil
        receivedBytes = 0; writtenBytes = 0; lastReceivedAt = nil
        phase = .connecting; status = "Opening digital-data stream; no startup bytes or radio commands are sent…"
        let mailbox = DStarDataMailbox(); self.mailbox = mailbox
        let discover = discover, connect = connect
        worker = Task.detached(priority: .utility) { [self] in
            var transport: (any SerialPacketTransport)?
            var failure: String?
            var framer = DStarDataFramer()
            var pending: [DStarDataRecord] = []
            var received = 0
            var nextPublish = ContinuousClock.now
            do {
                guard discover().contains(endpoint) else { throw SerialPacketError.unavailable }
                try Task.checkCancellation()
                let connection = try connect(endpoint, allowSending); transport = connection
                try Task.checkCancellation()
                await self.opened(id)
                while true {
                    try Task.checkCancellation()
                    if let outgoing = mailbox.take() {
                        guard outgoing.session == id, outgoing.expires > .now else {
                            await self.sent(id, review: outgoing, result: .cancelled); continue
                        }
                        do {
                            try Task.checkCancellation()
                            try connection.write(outgoing.bytes)
                            await self.sent(id, review: outgoing, result: .sent)
                        } catch {
                            await self.sent(id, review: outgoing, result: .failed)
                            throw error
                        }
                    }
                    if let bytes = try connection.read(), !bytes.isEmpty {
                        received += bytes.count
                        pending += framer.append(bytes)
                    }
                    pending += framer.flush()
                    if ContinuousClock.now >= nextPublish, received > 0 || !pending.isEmpty {
                        await self.receive(id, records: pending, bytes: received)
                        pending.removeAll(keepingCapacity: true); received = 0
                        nextPublish = .now.advanced(by: .milliseconds(100))
                    }
                    // The real USB read polls; this yield also bounds fake/empty streams.
                    try await Task.sleep(for: .milliseconds(10))
                }
            } catch is CancellationError {
            } catch {
                failure = "Digital-data connection ended: \(error.localizedDescription) Reconnect explicitly; pending sends are never retried."
                SkywaveLog.failure(.receiver, "D-STAR data stream ended.", error)
            }
            // Close before releasing the cross-interface radio lease.
            transport?.close()
            pending += framer.flush(force: true)
            await self.receive(id, records: pending, bytes: received)
            if let unsent = mailbox.take() { await self.sent(id, review: unsent, result: .cancelled) }
            await self.ended(id, failure: failure)
        }
    }

    func review(_ text: String, format: DStarDataFormat, ending: DStarDataEnding) throws -> DStarDataReview {
        guard canSend, let run else { throw KenwoodControlError.message("Open a connection with sending enabled before reviewing data.") }
        let bytes = try DStarDataCodec.encode(text, format: format, ending: ending)
        let review = DStarDataReview(id: UUID(), session: run, endpoint: connectionLabel, mode: mode, bytes: bytes, expires: Date().addingTimeInterval(reviewLifetime))
        approval = review
        return review
    }
    func send(_ review: DStarDataReview) throws {
        guard canSend, review.session == run, approval == review, review.expires > .now else {
            throw KenwoodControlError.message("This review expired or the connection changed. Review the data again.")
        }
        approval = nil
        guard mailbox?.put(review) == true else { throw KenwoodControlError.message("A send is already pending.") }
        sending = true; status = "Writing the reviewed bytes once. The radio may key automatically…"
    }
    func stop() {
        guard active, phase != .stopping else { return }
        approval = nil; sendingEnabled = false; phase = .stopping
        status = "Closing digital-data stream; queued data will not be retried."
        KenwoodUseMonitor.shared.update(run, phase: .stopping)
        worker?.cancel()
    }
    func clearHistory() { records = [] }

    private func opened(_ id: UUID) {
        guard run == id, phase == .connecting else { return }
        phase = .connected
        status = sendingEnabled ? "Connected · sending enabled for reviewed bytes only. No data received yet." : "Connected · receive-only. No data received yet."
        KenwoodUseMonitor.shared.update(id, phase: .connected)
        publishDetail()
    }
    private func receive(_ id: UUID, records: [DStarDataRecord], bytes: Int) {
        guard run == id else { return }
        if bytes > 0 { receivedBytes += bytes; lastReceivedAt = .now }
        if !records.isEmpty {
            self.records += records.map { record in var entry = record; entry.connection = connectionLabel; return entry }
            trim()
        }
        if phase == .connected, bytes > 0, !sending { status = "Connected · received stream bytes. Sender, delivery integrity and radio mode are not inferred." }
        if bytes > 0 { publishDetail() }
    }
    private func sent(_ id: UUID, review: DStarDataReview, result: DStarDataRecord.Direction) {
        guard run == id else { return }
        sending = false
        let detail: String
        switch result {
        case .sent:
            writtenBytes += review.bytes.count
            detail = "Serial write completed · RF delivery/recipient acknowledgement not verified"
        case .cancelled: detail = "Cancelled or expired before write · no automatic retry"
        default: detail = "Write failed; some bytes may have reached the radio · do not assume not transmitted · no retry"
        }
        records.append(DStarDataRecord(direction: result, bytes: review.bytes, detail: detail, connection: connectionLabel)); trim()
        if phase == .connected { status = detail }
        publishDetail()
    }
    private func ended(_ id: UUID, failure: String?) {
        guard run == id else { return }
        run = nil; worker = nil; mailbox = nil; approval = nil
        sending = false; sendingEnabled = false
        KenwoodUseMonitor.shared.end(id)
        phase = failure == nil ? .stopped : .failed
        status = failure ?? "Stopped. Radio settings remain as set on the handheld. Reconnect starts receive-only unless sending is explicitly enabled."
    }
    private func publishDetail() {
        guard let run, let endpoint else { return }
        KenwoodUseMonitor.shared.setDetail(run, "\(endpoint.kind.rawValue) · \(mode.rawValue) (declared) · \(sendingEnabled ? "Reviewed sending" : "RX only") · \(receivedBytes) bytes received · \(writtenBytes) written")
    }
    private func trim() {
        if records.count > 200 { records.removeFirst(records.count - 200) }
        var size = records.reduce(0) { $0 + $1.bytes.count }
        while size > 131_072, !records.isEmpty { size -= records.removeFirst().bytes.count }
    }
    private func fail(_ text: String) { phase = .failed; status = text }
}
