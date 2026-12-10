import Foundation

/// A display boundary, never permission to switch writers or reconnect a radio.
struct APRSMacMessageReviewContext: Equatable {
    let sourceID: String
    let station: String
    let path: String
    let route: APRSTransmitRoute?
    let connection: UUID?
    var authorizationID: String? = nil
}

@MainActor final class APRSMacMessageReview: Identifiable {
    struct Submission {
        let station: String
        let recipient: String
        let text: String
        let path: String
        let route: APRSTransmitRoute?
        let sender: @MainActor @Sendable ([UInt8]) async throws -> Void
    }
    let id = UUID()
    let context: APRSMacMessageReviewContext
    let recipient: String
    let text: String
    let createdAt: Date
    let expiresAt: Date
    let deadline: ContinuousClock.Instant
    let packetPreview: String
    private let sender: @MainActor @Sendable ([UInt8]) async throws -> Void
    private(set) var consumed = false
    private var invalidation: String?

    init(context: APRSMacMessageReviewContext, recipient: String, text: String,
         now: Date = .now, clock: ContinuousClock.Instant = .now,
         sender: @escaping @MainActor @Sendable ([UInt8]) async throws -> Void) throws {
        guard !context.sourceID.isEmpty, context.connection != nil,
              now.timeIntervalSince1970.isFinite else {
            throw APRSOperationError.invalid("Connect the intended transmit-enabled KISS source before reviewing.")
        }
        let packet = try APRSOutboundPacket.message(from: context.station, to: recipient,
            path: context.path, text: text, identifier: "00001")
        let peer = try APRSOutboundPacket.messageRecipient(recipient).text
        guard packet.source.text != peer else { throw APRSOperationError.invalid("Choose a recipient other than your own station callsign.") }
        if let route = context.route {
            guard route.valid, route.via.isRF, route.connection == context.connection,
                  (try? APRSAddress(route.callsign).text) == packet.source.text,
                  (try? APRSOutboundPacket.route(route.path)) == packet.path else {
                throw APRSOperationError.invalid("The sending route or station changed. Review again.")
            }
        }
        self.context = context; self.recipient = peer; self.text = text; self.sender = sender
        createdAt = now; expiresAt = now.addingTimeInterval(60); deadline = clock.advanced(by: .seconds(60))
        // The existing inbox allocates the real identifier only after Send.
        packetPreview = String(packet.tnc2.dropLast(5)) + "<assigned on Send>"
    }

    func invalidate(_ reason: String) { if invalidation == nil { invalidation = reason } }

    func problem(context current: APRSMacMessageReviewContext, recipient currentRecipient: String, text currentText: String,
                 hasSender: Bool, blocker: String?, now: Date = .now, clock: ContinuousClock.Instant = .now) -> String? {
        if consumed { return "This review has already been used. Review a new message." }
        if let invalidation { return invalidation }
        guard now.timeIntervalSince1970.isFinite, now >= createdAt, now < expiresAt, clock < deadline else {
            return refuse("This message review expired or its clock changed. Review again.")
        }
        guard context == current, (try? APRSAddress(currentRecipient).text) == recipient, currentText == text else {
            return refuse("The source, station, route or draft changed. Edit and review again.")
        }
        if let blocker { return refuse(blocker) }
        return hasSender ? nil : refuse("Transmit access ended. Connect and review again.")
    }
    private func refuse(_ reason: String) -> String { invalidation = reason; return reason }

    func consume(context current: APRSMacMessageReviewContext, recipient: String, text: String,
                 hasSender: Bool, blocker: String?, now: Date = .now, clock: ContinuousClock.Instant = .now) throws -> Submission {
        // A Send attempt consumes the review even when a final check refuses it.
        let issue = problem(context: current, recipient: recipient, text: text, hasSender: hasSender, blocker: blocker, now: now, clock: clock)
        consumed = true
        if let issue { throw APRSOperationError.invalid(issue) }
        return .init(station: context.station, recipient: self.recipient, text: self.text,
                     path: context.path, route: context.route, sender: sender)
    }
}
