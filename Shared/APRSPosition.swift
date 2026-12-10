import Foundation

@MainActor protocol APRSDevicePositionTracking: AnyObject {
    func start(_ update: @escaping @MainActor (Result<APRSPositionFix, Error>) -> Void)
    func stop()
}


typealias APRSPositionPacketSender = @MainActor @Sendable (APRSOutboundPacket, APRSPositionFix, TimeInterval) async throws -> Void

enum APRSPositionAccessError: Error { case denied }

enum APRSPositionSource: String, CaseIterable, Identifiable, Sendable {
    case manual = "Manual / saved", device = "This device", radio = "Radio GPS"
    var id: Self { self }
}

/// Provenance is local to a position provider, never inferred from received
/// stations, map center, a saved history entry or an outgoing packet.
struct APRSPositionFix: Equatable, Sendable, Identifiable {
    let id: UUID
    let source: APRSPositionSource
    let provider: String
    let latitude: Double
    let longitude: Double
    let timestamp: Date
    let receivedAt: Date
    let accuracy: Double?
    let speed: Double?
    let course: Double?
    init(source: APRSPositionSource, provider: String, latitude: Double, longitude: Double,
         timestamp: Date, receivedAt: Date, accuracy: Double? = nil, speed: Double? = nil, course: Double? = nil) throws {
        guard latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude), (-180...180).contains(longitude),
              timestamp.timeIntervalSince1970.isFinite, receivedAt.timeIntervalSince1970.isFinite,
              !provider.isEmpty, provider.count <= 160,
              accuracy == nil || (accuracy!.isFinite && (0...10_000_000).contains(accuracy!)),
              speed == nil || (speed!.isFinite && (0...100).contains(speed!)),
              course == nil || (course!.isFinite && (0..<360).contains(course!)) else {
            throw APRSOperationError.invalid("The position source returned an invalid fix.")
        }
        id = UUID(); self.source = source; self.provider = provider
        self.latitude = latitude; self.longitude = longitude; self.timestamp = timestamp; self.receivedAt = receivedAt
        self.accuracy = accuracy; self.speed = speed; self.course = course
    }
    var latitudeText: String { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), latitude) }
    var longitudeText: String { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), longitude) }
    func problem(at date: Date, maximumAge: TimeInterval = 120, movement: Bool = false) -> String? {
        guard source != .manual else { return movement ? "Movement-aware beaconing needs a live device or radio GPS source." : nil }
        if let problem = timeProblem(at: date, maximumAge: maximumAge) { return problem }
        if let accuracy, accuracy > (movement ? 100 : 1_000) { return "Position accuracy is too low. Wait for a better fix." }
        return nil
    }
    func timeProblem(at date: Date, maximumAge: TimeInterval = 120) -> String? {
        let age = date.timeIntervalSince(timestamp), receipt = date.timeIntervalSince(receivedAt)
        guard (-3...maximumAge).contains(age), (-3...maximumAge).contains(receipt) else { return "Position is stale or its clock changed. Wait for a fresh fix." }
        return nil
    }
    func summary(at date: Date) -> String {
        if source == .manual { return "Manual / saved position · GPS freshness is not known" }
        let seconds = date.timeIntervalSince(timestamp)
        let age = seconds.isFinite && seconds <= 86_400 ? "\(Int(max(0,seconds))) s old" : "older than a day"
        let precision = accuracy.map { " · ±\(Int($0.rounded())) m" } ?? " · accuracy not supplied"
        return "\(source.rawValue) · \(age)\(precision)"
    }
    func distance(to other: Self) -> Double {
        let a = latitude * .pi / 180, b = other.latitude * .pi / 180
        let dl = (other.latitude-latitude) * .pi / 180, dn = (other.longitude-longitude) * .pi / 180
        let h = sin(dl/2)*sin(dl/2) + cos(a)*cos(b)*sin(dn/2)*sin(dn/2)
        return 6_371_000 * 2 * atan2(sqrt(min(1,max(0,h))), sqrt(max(0,1-h)))
    }
    func bearing(to other: Self) -> Double {
        let a = latitude * .pi / 180, b = other.latitude * .pi / 180, d = (other.longitude-longitude) * .pi / 180
        return (atan2(sin(d)*cos(b), cos(a)*sin(b)-sin(a)*cos(b)*cos(d)) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }
}

struct APRSBeaconTemplate: Equatable, Sendable {
    let callsign: String
    let path: String
    let symbol: String
    let comment: String
    let messaging: Bool
    func packet(at fix: APRSPositionFix) throws -> APRSOutboundPacket {
        try .beacon(from: callsign, path: path, latitude: fix.latitude, longitude: fix.longitude,
                    symbol: symbol, comment: comment, messagingCapable: messaging)
    }
}

struct APRSMovementPolicy: Equatable, Sendable {
    var minimumSeconds: TimeInterval = 60
    var movingSeconds: TimeInterval = 120
    var stationarySeconds: TimeInterval = 1_800
    var minimumMeters: Double = 100
    var turnDegrees: Double = 45
    /// Nil keeps the reviewed session armed until explicitly stopped or invalidated.
    var sessionMinutes: Int? = 60
    var sessionDescription: String { sessionMinutes.map { "\($0) minutes" } ?? "Indefinite (until stopped)" }
    var valid: Bool {
        minimumSeconds.isFinite && movingSeconds.isFinite && stationarySeconds.isFinite && minimumMeters.isFinite && turnDegrees.isFinite &&
        (60...600).contains(minimumSeconds) && (minimumSeconds...1_800).contains(movingSeconds) &&
        (movingSeconds...7_200).contains(stationarySeconds) && (50...5_000).contains(minimumMeters) &&
        (20...180).contains(turnDegrees) && (sessionMinutes.map { (5...120).contains($0) } ?? true)
    }
    func reason(fix: APRSPositionFix, last: APRSPositionFix?, lastTime: Date?, lastCourse: Double?, at date: Date) -> String? {
        guard valid else { return nil }
        guard let last, let lastTime else { return "Initial session beacon" }
        let elapsed = date.timeIntervalSince(lastTime)
        guard elapsed >= minimumSeconds else { return nil }
        let distance = last.distance(to: fix)
        // Accuracy-sized jitter must not count as a movement or a turn.
        let threshold = max(minimumMeters, (fix.accuracy ?? 0) + (last.accuracy ?? 0))
        if distance >= threshold {
            let seconds = fix.timestamp.timeIntervalSince(last.timestamp)
            let speed = fix.speed ?? (seconds > 0 ? min(100,distance/seconds) : 0)
            let interval = min(stationarySeconds, max(movingSeconds, movingSeconds * 25 / max(1,speed)))
            if let course = fix.course ?? (distance >= threshold ? last.bearing(to: fix) : nil), let lastCourse, speed >= 2 {
                let delta = abs(course-lastCourse)
                if min(delta,360-delta) >= turnDegrees { return "Turn with confirmed movement" }
            }
            if elapsed >= interval { return "Moving · speed-adjusted interval" }
        }
        return elapsed >= stationarySeconds ? "Stationary interval" : nil
    }
}
