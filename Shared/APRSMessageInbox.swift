import Combine
import Foundation

typealias APRSPacketSender = @MainActor @Sendable ([UInt8]) async throws -> Void

struct APRSMessageRecord: Identifiable, Codable, Sendable {
    enum Direction: String, Codable, Sendable { case received, sent }
    enum Delivery: String, Codable, Sendable {
        case received, waiting, acknowledged, rejected, timedOut, cancelled, failed
        var label: String {
            switch self {
            case .received: "Received"
            case .waiting: "Awaiting acknowledgement"
            case .acknowledged: "Acknowledged"
            case .rejected: "Rejected by recipient"
            case .timedOut: "No acknowledgement"
            case .cancelled: "Retries cancelled"
            case .failed: "Send failed"
            }
        }
    }
    let id: UUID
    let time: Date
    var lastHeard: Date
    let source: String
    let addressee: String
    let text: String
    let identifier: String?
    let kind: APRSMessage.Kind
    let direction: Direction
    var delivery: Delivery
    var attempts: Int
    var copies: Int
    var transmitRoute: APRSTransmitRoute? = nil
    /// Actual input of the newest received copy, independent of its path.
    var receivedVia: APRSReceiveSource? = nil
    /// Input and time of the matching response that established delivery.
    /// These never replace the original outgoing route.
    var deliveryReceivedVia: APRSReceiveSource? = nil
    var deliveryReceivedAt: Date? = nil
    var detail: String?
}

/// Shared by all APRS inputs. Only the caller's explicit KISS sender can transmit.
@MainActor
final class APRSMessageInbox: ObservableObject {
    let conversations: APRSRadioConversationStore
    @Published private(set) var records: [APRSMessageRecord] = []
    @Published private(set) var storageError: String?
    @Published private(set) var acknowledgementStatus = ""
    @Published private(set) var peerReceipt: APRSPeerReceipt?
    private var connectionMessages: Set<UUID> = []
    var onNewMessage: ((APRSMessageRecord) -> Void)?
    var hasPending: Bool { records.contains { $0.delivery == .waiting } }
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var deadlines: [UUID: Task<Void, Never>] = [:]
    private var acknowledgements: [String: Task<Void, Never>] = [:]
    private var lastAcknowledged: [String: Date] = [:]
    private let historyURL: URL?
    private let preferences: UserDefaults?
    private let preferenceKey: String
    private let retryDelays: [Duration]
    private var nextIdentifier = UInt32.random(in: 0..<60_466_176)

    nonisolated static var defaultHistoryURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Skywave SDR/APRS/messages.json")
    }

    init(historyURL: URL? = APRSMessageInbox.defaultHistoryURL, preferences: UserDefaults? = nil,
         preferenceKey: String = "directAPRSMessages",
         retryDelays: [Duration] = [.seconds(30), .seconds(60), .seconds(120), .seconds(120)]) {
        self.historyURL = historyURL
        self.preferences = preferences
        self.preferenceKey = preferenceKey
        let readPreferences = preferences ?? (historyURL == nil ? nil : .standard)
        let readKey = preferences == nil ? "radioConversationRead:" + (historyURL?.standardizedFileURL.path ?? UUID().uuidString) : preferenceKey
        conversations = APRSRadioConversationStore(preferences: readPreferences, key: readKey + ".read.v1")
        self.retryDelays = retryDelays.isEmpty ? [.seconds(30)] : retryDelays
        if let data = preferences?.data(forKey: preferenceKey), data.count <= 2_000_000 {
            records = Array(((try? JSONDecoder().decode([APRSMessageRecord].self, from: data)) ?? []).prefix(500))
        } else if let historyURL, FileManager.default.fileExists(atPath: historyURL.path) {
            do {
                let size = try historyURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 2_000_000 else { throw APRSOperationError.invalid("The APRS message history is too large to load.") }
                records = Array(try JSONDecoder().decode([APRSMessageRecord].self, from: Data(contentsOf: historyURL)).prefix(500))
                for index in records.indices where records[index].delivery == .waiting {
                    records[index].delivery = .cancelled
                    records[index].detail = "The previous session ended. Messages are never resent automatically after relaunch."
                }
            } catch { storageError = "Could not load APRS message history: \(error.localizedDescription)" }
        }
        for index in records.indices where records[index].delivery == .waiting {
            records[index].delivery = .cancelled
            records[index].detail = "The previous session ended. Review and send again when ready."
        }
    }

    deinit {
        for task in tasks.values { task.cancel() }
        for task in deadlines.values { task.cancel() }
        for task in acknowledgements.values { task.cancel() }
    }

    func receive(_ packet: APRSPacket, localCallsign: String, path: String,
                 acknowledge: Bool, send: APRSPacketSender?) {
        guard let message = APRSMessage.parse(packet) else { return }
        let local = (try? APRSAddress(localCallsign))?.text
        // Match both endpoints and the identifier; an unrelated station cannot complete an outbox entry.
        if message.kind == .acknowledgement || message.kind == .rejection {
            if let number = message.identifier.map({ APRSMessage.parts($0).number }) {
                finish(number: number, from: message.source, to: message.addressee,
                       delivery: message.kind == .acknowledgement ? .acknowledged : .rejected, at: packet.time, via: packet.receivedVia)
            }
        }
        if let reply = message.replyAcknowledgement, message.kind != .rejection {
            finish(number: reply, from: message.source, to: message.addressee, delivery: .acknowledged, at: packet.time, via: packet.receivedVia)
        }
        let duplicateWindow: TimeInterval = message.identifier == nil ? 30 : 1_800
        if let index = records.firstIndex(where: {
            $0.direction == .received && $0.source == message.source && $0.addressee == message.addressee &&
            $0.identifier.map { APRSMessage.parts($0).number } == message.identifier.map { APRSMessage.parts($0).number } &&
            $0.text == message.text && $0.kind == message.kind &&
            abs(packet.time.timeIntervalSince($0.lastHeard)) < duplicateWindow
        }) {
            records[index].copies += 1
            if packet.time >= records[index].lastHeard {
                records[index].lastHeard = packet.time
                records[index].receivedVia = packet.receivedVia
            }
        } else {
            records.insert(APRSMessageRecord(id: UUID(), time: packet.time, lastHeard: packet.time,
                                             source: message.source, addressee: message.addressee, text: message.text,
                                             identifier: message.identifier, kind: message.kind, direction: .received,
                                             delivery: .received, attempts: 0, copies: 1, receivedVia: packet.receivedVia), at: 0)
            onNewMessage?(records[0])
        }
        trimAndSave()
        // No ACKs for group traffic, bulletins, telemetry, queries or unnumbered messages.
        guard acknowledge, let send, let local, message.addressee == local,
              message.source != local, message.kind == .text, !message.text.hasPrefix("?"),
              !["ALL", "QST", "CQ"].contains(message.addressee),
              packet.receivedVia?.isRF != false,
              let identifier = message.identifier,
              let response = try? APRSOutboundPacket.acknowledgement(from: local, to: message.source, path: path, identifier: identifier) else { return }
        let key = "\(local):\(message.source):\(APRSMessage.parts(identifier).number)"
        guard acknowledgements[key] == nil, acknowledgements.count < 16,
              lastAcknowledged[key].map({ packet.time.timeIntervalSince($0) >= 30 }) ?? true else { return }
        lastAcknowledged = lastAcknowledged.filter { packet.time.timeIntervalSince($0.value) < 1_800 }
        lastAcknowledged[key] = packet.time
        acknowledgements[key] = Task { [weak self] in
            defer { self?.acknowledgements[key] = nil }
            do {
                try Task.checkCancellation()
                try await send(response.ax25)
                self?.acknowledgementStatus = "Acknowledgement handed to the TNC."
            } catch {
                guard !Task.isCancelled else { return }
                self?.acknowledgementStatus = "Acknowledgement failed: \(error.localizedDescription)"
            }
        }
    }

    @discardableResult
    func sendMessage(from: String, to: String, path: String, text: String, route: APRSTransmitRoute? = nil, send: @escaping APRSPacketSender) throws -> UUID {
        if let route {
            guard route.valid, (try? APRSAddress(from).text) == (try? APRSAddress(route.callsign).text),
                  (try? APRSOutboundPacket.route(path)) == (try? APRSOutboundPacket.route(route.path)) else {
                throw APRSOperationError.invalid("The sending route or station changed. Review this message again.")
            }
        }
        guard records.filter({ $0.delivery == .waiting }).count < 5 else {
            throw APRSOperationError.invalid("Wait for or cancel an existing message before adding more than five pending messages.")
        }
        let identifier = newIdentifier()
        let packet = try APRSOutboundPacket.message(from: from, to: to, path: path, text: text, identifier: identifier)
        let recipient = try APRSAddress(to).text
        guard packet.source.text != recipient else { throw APRSOperationError.invalid("Choose a recipient other than your own station callsign.") }
        let id = UUID(), now = Date.now
        connectionMessages.insert(id)
        records.insert(APRSMessageRecord(id: id, time: now, lastHeard: now, source: packet.source.text,
                                         addressee: recipient, text: text, identifier: identifier, kind: .text,
                                         direction: .sent, delivery: .waiting, attempts: 0, copies: 1, transmitRoute: route), at: 0)
        trimAndSave()
        let delays = retryDelays
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: delays.reduce(.zero, +))
        tasks[id] = Task { [weak self] in
            defer { self?.tasks[id] = nil; self?.deadlines.removeValue(forKey: id)?.cancel() }
            for delay in delays {
                guard !Task.isCancelled, self?.isWaiting(id) == true else { return }
                guard clock.now < deadline else {
                    self?.update(id) { $0.delivery = .timedOut; $0.detail = "The message retry window expired." }
                    return
                }
                self?.update(id) { $0.attempts += 1 }
                do {
                    try await send(packet.ax25)
                    guard !Task.isCancelled, self?.isWaiting(id) == true else { return }
                    self?.update(id) { $0.detail = "Handed to the TNC; delivery awaits an APRS acknowledgement." }
                    try await Task.sleep(for: delay)
                } catch {
                    guard !Task.isCancelled, self?.isWaiting(id) == true else { return }
                    self?.update(id) { $0.delivery = .failed; $0.detail = error.localizedDescription }
                    return
                }
            }
            if self?.isWaiting(id) == true { self?.update(id) { $0.delivery = .timedOut } }
        }
        deadlines[id] = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard self?.isWaiting(id) == true else { return }
            self?.tasks.removeValue(forKey: id)?.cancel()
            self?.update(id) { $0.delivery = .timedOut; $0.detail = "The message retry window expired." }
        }
        return id
    }

    func cancel(_ id: UUID, reason: String = "Further retries cancelled.") {
        tasks.removeValue(forKey: id)?.cancel()
        deadlines.removeValue(forKey: id)?.cancel()
        if isWaiting(id) { update(id) { $0.delivery = .cancelled; $0.detail = reason } }
    }

    func cancelPending(reason: String = "Reception ended; further transmissions cancelled.") {
        for id in records.filter({ $0.delivery == .waiting }).map(\.id) { cancel(id, reason: reason) }
        cancelAcknowledgements()
    }

    func cancelAcknowledgements() {
        for task in acknowledgements.values { task.cancel() }
        acknowledgements.removeAll()
    }

    func clearHistory() {
        guard !hasPending else { return }
        records.removeAll()
        beginConnection()
        trimAndSave()
    }

    /// Repair replies rejected by older parsers, at archive load only. Never
    /// notify, send ACKs, resume retries or turn saved history into live health.
    func recoverTerminatedMessages(from packets: [APRSPacket]) {
        guard !hasPending, connectionMessages.isEmpty else { return }
        var changed = false
        for packet in packets.sorted(by: { $0.time < $1.time }) {
            guard packet.time.timeIntervalSince1970.isFinite,
                  packet.body.utf8.last == 13 || packet.body.utf8.last == 10,
                  let message = APRSMessage.parse(packet) else { continue }
            if let identifier = message.identifier, message.kind == .acknowledgement || message.kind == .rejection {
                finish(number: APRSMessage.parts(identifier).number, from: message.source, to: message.addressee,
                       delivery: message.kind == .acknowledgement ? .acknowledged : .rejected, at: packet.time, via: packet.receivedVia, historical: true)
            }
            if let reply = message.replyAcknowledgement, message.kind != .rejection {
                finish(number: reply, from: message.source, to: message.addressee, delivery: .acknowledged, at: packet.time, via: packet.receivedVia, historical: true)
            }
            let duplicateWindow: TimeInterval = message.identifier == nil ? 30 : 1_800
            if let index = records.firstIndex(where: {
                $0.direction == .received && $0.source == message.source && $0.addressee == message.addressee
                    && $0.identifier.map { APRSMessage.parts($0).number } == message.identifier.map { APRSMessage.parts($0).number }
                    && $0.text == message.text && $0.kind == message.kind
                    && (($0.time...max($0.time, $0.lastHeard)).contains(packet.time)
                        || abs(packet.time.timeIntervalSince($0.lastHeard)) < duplicateWindow)
            }) {
                if packet.time > records[index].lastHeard {
                    records[index].lastHeard = packet.time
                    records[index].receivedVia = packet.receivedVia
                    changed = true
                }
            } else {
                records.insert(.init(id: packet.id, time: packet.time, lastHeard: packet.time,
                    source: message.source, addressee: message.addressee, text: message.text,
                    identifier: message.identifier, kind: message.kind, direction: .received,
                    delivery: .received, attempts: 0, copies: 1, receivedVia: packet.receivedVia,
                    detail: "Recovered from saved packet history."), at: 0)
                changed = true
            }
        }
        if changed { records.sort { $0.time > $1.time }; trimAndSave() }
    }

    private func isWaiting(_ id: UUID) -> Bool { records.first { $0.id == id }?.delivery == .waiting }

    /// Reset only ephemeral health evidence; delivery history keeps its meaning.
    func beginConnection() { peerReceipt = nil; connectionMessages.removeAll() }

    private func finish(number: String, from: String, to: String, delivery: APRSMessageRecord.Delivery, at date: Date,
                        via: APRSReceiveSource?, historical: Bool = false) {
        guard let record = records.first(where: {
            $0.direction == .sent && $0.attempts > 0 && $0.delivery != .acknowledged && $0.delivery != .rejected &&
            $0.source == to && $0.addressee == from && $0.identifier == number
                && (!historical || $0.time <= date)
        }) else { return }
        tasks.removeValue(forKey: record.id)?.cancel()
        deadlines.removeValue(forKey: record.id)?.cancel()
        if !historical, connectionMessages.contains(record.id) {
            peerReceipt = .init(peer: from, localStation: to, identifier: number, receivedAt: date, rejected: delivery == .rejected)
        }
        update(record.id) {
            $0.delivery = delivery; $0.detail = nil
            $0.deliveryReceivedVia = via; $0.deliveryReceivedAt = date
        }
    }

    private func update(_ id: UUID, _ change: (inout APRSMessageRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        change(&records[index])
        trimAndSave()
    }

    private func newIdentifier() -> String {
        while true {
            nextIdentifier = (nextIdentifier + 1) % 60_466_176
            let value = String(nextIdentifier, radix: 36).uppercased()
            let identifier = String(repeating: "0", count: 5 - value.count) + value
            if !records.contains(where: { $0.identifier == identifier }) { return identifier }
        }
    }

    private func trimAndSave() {
        while records.count > 500, let index = records.lastIndex(where: { $0.delivery != .waiting }) { records.remove(at: index) }
        connectionMessages.formIntersection(records.map(\.id))
        if let preferences {
            do { preferences.set(try JSONEncoder().encode(records), forKey: preferenceKey); storageError = nil }
            catch { storageError = "Could not save APRS messages." }
            return
        }
        guard let historyURL else { return }
        do {
            try FileManager.default.createDirectory(at: historyURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(records).write(to: historyURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: historyURL.path)
            storageError = nil
        } catch { storageError = "Could not save APRS message history: \(error.localizedDescription)" }
    }
}
