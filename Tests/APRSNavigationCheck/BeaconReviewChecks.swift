import Foundation

@MainActor func checkUSBBeaconReviews() async throws -> Int {
    var checks = 0
    func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
    var date = Date(), clock = ContinuousClock.now
    var connection: UUID? = UUID()
    var frames: [[UInt8]] = []
    let packet = try APRSOutboundPacket.beacon(from: "N0TEST-9", path: "", latitude: 34, longitude: -84, symbol: ">", comment: "Review QA")
    let beacon = APRSBeaconTransmitter(now: { date }, clock: { clock })
    func review(_ position: APRSPositionFix? = nil) {
        beacon.reviewOnce(packet, position: position, connection: { connection }, send: { frames.append($0) })
    }
    func settle() async { for _ in 0..<100 where beacon.isSending { await Task.yield() } }
    review()
    check(beacon.preview != nil && beacon.reviewCanTransmit && frames.isEmpty, "USB review never submits a packet")
    beacon.transmitReviewed(beacon.preview!.id, confirmed: false)
    check(beacon.preview == nil && frames.isEmpty, "Unconfirmed USB review is consumed without transmission")
    review(); let successfulID = beacon.preview!.id
    beacon.transmitReviewed(successfulID, confirmed: true); await settle()
    check(frames == [packet.ax25] && !beacon.isSending, "Confirmed USB review submits exactly its frozen packet")
    beacon.transmitReviewed(successfulID, confirmed: true); await settle()
    check(frames.count == 1, "Consumed USB review cannot replay")
    review(); let changed = beacon.preview!.id; connection = UUID()
    check(!beacon.reviewCanTransmit, "USB review detects a replaced connection")
    beacon.transmitReviewed(changed, confirmed: true); await settle()
    check(frames.count == 1 && beacon.preview == nil, "Connection changes consume the review without sending")
    review(); let expired = beacon.preview!.id; date.addTimeInterval(61)
    beacon.transmitReviewed(expired, confirmed: true); await settle()
    check(frames.count == 1, "Wall-clock review expiry sends nothing")
    review(); let monotonic = beacon.preview!.id; clock = clock.advanced(by: .seconds(61))
    beacon.transmitReviewed(monotonic, confirmed: true); await settle()
    check(frames.count == 1, "Monotonic review expiry cannot be extended by the wall clock")
    let old = try APRSPositionFix(source: .device, provider: "this-device", latitude: 34, longitude: -84,
        timestamp: date.addingTimeInterval(-121), receivedAt: date, accuracy: 5)
    review(old)
    check(beacon.preview == nil && frames.count == 1, "Stale GPS cannot create a USB review")
    let aging = try APRSPositionFix(source: .device, provider: "this-device", latitude: 34, longitude: -84,
        timestamp: date.addingTimeInterval(-119), receivedAt: date, accuracy: 5)
    review(aging); let agingID = beacon.preview!.id
    date.addTimeInterval(2); clock = clock.advanced(by: .seconds(2))
    beacon.transmitReviewed(agingID, confirmed: true); await settle()
    check(frames.count == 1, "GPS freshness bounds the USB review lifetime")
    review(); let cancelled = beacon.preview!.id; beacon.cancelReview()
    beacon.transmitReviewed(cancelled, confirmed: true); await settle()
    check(frames.count == 1, "Cancelling the editor review prevents submission")
    review(); let stopped = beacon.preview!.id; beacon.stop()
    beacon.transmitReviewed(stopped, confirmed: true); await settle()
    check(frames.count == 1 && beacon.preview == nil, "Stopping APRS invalidates the reviewed sender")
    let route = APRSTransmitRoute(via: .init(kind: .kenwoodUSB), callsign: packet.source.text, path: "", connection: connection)
    beacon.reviewOnce(packet, route: route, connection: { connection }, send: { frames.append($0) })
    check(beacon.preview?.route == route && frames.count == 1, "USB beacon review freezes the chosen radio, station and connection without sending")
    beacon.cancelReview()
    let wrongPath = APRSTransmitRoute(via: route.via, callsign: route.callsign, path: "WIDE2-1", connection: connection)
    beacon.reviewOnce(packet, route: wrongPath, connection: { connection }, send: { _ in preconditionFailure("Wrong route submitted") })
    check(beacon.preview == nil && frames.count == 1, "A beacon review cannot describe a path different from its frozen packet")
    connection = nil; review()
    check(beacon.preview == nil && frames.count == 1, "Receive-only or disconnected USB cannot create a review")
    print("USB beacon reviews: \(checks) checks passed; injected sender only, no RF.")
    return checks
}
