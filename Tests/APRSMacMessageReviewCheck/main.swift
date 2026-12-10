import Foundation

@MainActor private final class Writer { var frames: [[UInt8]] = [] }

@main @MainActor struct APRSMacMessageReviewCheck {
    static var count = 0
    static func check(_ value: @autoclosure () -> Bool, _ label: String) { precondition(value(), label); count += 1 }
    static func rejects(_ label: String, _ work: () throws -> Void) {
        do { try work(); preconditionFailure(label) } catch { count += 1 }
    }
    static func main() async throws {
        let writer = Writer(), unusedWriter = Writer()
        let now = Date(timeIntervalSince1970: 1_800_000_000), clock = ContinuousClock.now, connection = UUID()
        let route = APRSTransmitRoute(via: .init(kind: .kenwoodUSB), callsign: "N0QA-7", path: "WIDE1-1", connection: connection)
        let context = APRSMacMessageReviewContext(sourceID: "kiss|kenwood-usb", station: "N0QA-7", path: "WIDE1-1", route: route, connection: connection, authorizationID: "A")
        func make() -> APRSMacMessageReview {
            try! .init(context: context, recipient: "N0PEER-9", text: "Review test", now: now, clock: clock, sender: { writer.frames.append($0) })
        }
        let review = make()
        check(writer.frames.isEmpty, "Opening Review cannot send, enqueue, retry or acknowledge")
        check(review.context == context && review.recipient == "N0PEER-9" && review.text == "Review test",
              "Station, physical/source route, recipient and text are frozen")
        check(review.packetPreview.contains("{<assigned on Send>") && !review.packetPreview.contains("{00001"),
              "Preview does not invent the existing inbox's future message identifier")
        check(review.problem(context: context, recipient: "n0peer-9", text: "Review test", hasSender: true, blocker: nil, now: now, clock: clock) == nil,
              "A valid current route can review the exact normalized recipient")
        let message = try review.consume(context: context, recipient: "N0PEER-9", text: "Review test", hasSender: true, blocker: nil, now: now, clock: clock)
        check(writer.frames.isEmpty, "Consuming a review returns its original sender without automatically invoking it")
        let actual = try APRSOutboundPacket.message(from: message.station, to: message.recipient, path: message.path, text: message.text, identifier: "12345")
        try await message.sender(actual.ax25)
        check(writer.frames == [actual.ax25] && unusedWriter.frames.isEmpty && message.route == route,
              "The caller invokes only the frozen source sender and supplies the existing inbox's identifier")
        rejects("A second Send must fail") { _ = try review.consume(context: context, recipient: "N0PEER-9", text: "Review test", hasSender: true, blocker: nil, now: now, clock: clock) }
        check(review.problem(context: context, recipient: "N0PEER-9", text: "Review test", hasSender: true, blocker: nil, now: now, clock: clock) != nil,
              "Used review stays disabled")
        let changedSource = APRSMacMessageReviewContext(sourceID: "kiss|other-usb", station: context.station, path: context.path, route: route, connection: connection, authorizationID: "A")
        check(make().problem(context: changedSource, recipient: "N0PEER-9", text: "Review test", hasSender: true, blocker: nil, now: now, clock: clock) != nil,
              "A source/window switch invalidates the frozen review")
        let changedConnection = APRSMacMessageReviewContext(sourceID: context.sourceID, station: context.station, path: context.path, route: route, connection: UUID(), authorizationID: "A")
        check(make().problem(context: changedConnection, recipient: "N0PEER-9", text: "Review test", hasSender: true, blocker: nil, now: now, clock: clock) != nil,
              "Reconnect cannot redirect an old review")
        let changedAccess = APRSMacMessageReviewContext(sourceID: context.sourceID, station: context.station, path: context.path, route: route, connection: connection, authorizationID: "B")
        check(make().problem(context: changedAccess, recipient: "N0PEER-9", text: "Review test", hasSender: true, blocker: nil, now: now, clock: clock) != nil,
              "A changed transmit grant requires a new review")
        let changedStation = APRSMacMessageReviewContext(sourceID: context.sourceID, station: "N0QA-8", path: context.path, route: route, connection: connection, authorizationID: "A")
        check(make().problem(context: changedStation, recipient: "N0PEER-9", text: "Review test", hasSender: true, blocker: nil, now: now, clock: clock) != nil,
              "Station edits cannot change a reviewed sender")
        let changedPath = APRSMacMessageReviewContext(sourceID: context.sourceID, station: context.station, path: "", route: route, connection: connection, authorizationID: "A")
        check(make().problem(context: changedPath, recipient: "N0PEER-9", text: "Review test", hasSender: true, blocker: nil, now: now, clock: clock) != nil,
              "Path edits cannot change a reviewed route")
        check(make().problem(context: context, recipient: "N0PEER-8", text: "Review test", hasSender: true, blocker: nil, now: now, clock: clock) != nil,
              "Recipient edits require review again")
        check(make().problem(context: context, recipient: "N0PEER-9", text: "Changed", hasSender: true, blocker: nil, now: now, clock: clock) != nil,
              "Message edits require review again")
        check(make().problem(context: context, recipient: "N0PEER-9", text: "Review test", hasSender: false, blocker: nil, now: now, clock: clock) != nil,
              "Missing current sender blocks Send")
        let refused = make()
        rejects("Changed foreground/recovery/access blockers prevent Send") {
            _ = try refused.consume(context: context, recipient: "N0PEER-9", text: "Review test", hasSender: true, blocker: "Recovery required", now: now, clock: clock)
        }
        check(refused.consumed, "Even a refused Send consumes the one-shot review")
        check(make().problem(context: context, recipient: "N0PEER-9", text: "Review test", hasSender: true, blocker: nil, now: now.addingTimeInterval(60), clock: clock) != nil,
              "Wall clock expiry is bounded at exactly sixty seconds")
        check(make().problem(context: context, recipient: "N0PEER-9", text: "Review test", hasSender: true, blocker: nil, now: now, clock: clock.advanced(by: .seconds(60))) != nil,
              "Monotonic expiry works even if wall time does not advance")
        check(make().problem(context: context, recipient: "N0PEER-9", text: "Review test", hasSender: true, blocker: nil, now: now.addingTimeInterval(-1), clock: clock) != nil,
              "Clock rollback cannot extend a review")
        let invalidated = make(); invalidated.invalidate("Draft changed"); invalidated.invalidate("Other change")
        check(invalidated.problem(context: context, recipient: "N0PEER-9", text: "Review test", hasSender: true, blocker: nil, now: now, clock: clock) == "Draft changed",
              "Changing back after invalidation cannot revive a cancelled review")
        let expired = make()
        _ = expired.problem(context: context, recipient: "N0PEER-9", text: "Review test", hasSender: true, blocker: nil, now: now.addingTimeInterval(60), clock: clock)
        check(expired.problem(context: context, recipient: "N0PEER-9", text: "Review test", hasSender: true, blocker: nil, now: now, clock: clock) != nil,
              "An observed expiry cannot revive after resetting the wall clock")
        let stale = make()
        _ = stale.problem(context: changedSource, recipient: "N0PEER-9", text: "Review test", hasSender: true, blocker: nil, now: now, clock: clock)
        check(stale.problem(context: context, recipient: "N0PEER-9", text: "Review test", hasSender: true, blocker: nil, now: now, clock: clock) != nil,
              "An observed source mismatch cannot revive when the old source is reselected")
        let noConnection = APRSMacMessageReviewContext(sourceID: context.sourceID, station: context.station, path: context.path, route: nil, connection: nil)
        rejects("A disconnected source cannot create a review") { _ = try APRSMacMessageReview(context: noConnection, recipient: "N0PEER-9", text: "Review test", sender: { _ in }) }
        rejects("Self messages cannot be reviewed") { _ = try APRSMacMessageReview(context: context, recipient: context.station, text: "Review test", sender: { _ in }) }
        rejects("Invalid text cannot be reviewed") { _ = try APRSMacMessageReview(context: context, recipient: "N0PEER-9", text: "Non-ASCII é", sender: { _ in }) }
        check(writer.frames.count == 1, "Every refused, expired, edited or cancelled review leaves writer counts unchanged")
        print("PASS: \(count) Mac RF message review assertions; frozen source/route/sender, explicit-only submission, single use, field/access/reconnect invalidation and wall/monotonic expiry. No transports, inbox writes, location, Keychain or network used.")
    }
}
