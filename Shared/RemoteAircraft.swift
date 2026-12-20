import Foundation

/// Only the Mac's free 1090 MHz receivers are offered for a new session.
struct RemoteAircraftReceiver: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
}

struct RemoteAircraftPosition: Codable, Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    let receivedAt: Date

    var valid: Bool {
        (-90...90).contains(latitude) && (-180...180).contains(longitude)
            && abs(receivedAt.timeIntervalSince1970) < 4_000_000_000
    }
}

/// A single reported fix per ICAO address keeps even a full decoder snapshot
/// inside the frame limit. The TV builds a trail from successive fixes.
struct RemoteAircraftTrack: Codable, Equatable, Identifiable, Sendable {
    let id: UInt32
    let callsign: String?
    let lastSeen: Date
    let altitudeFeet: Int?
    let altitudeIsGNSS: Bool
    let groundSpeedKnots: Double?
    let trueTrackDegrees: Double?
    let verticalRateFeetPerMinute: Int?
    let verticalRateIsGNSS: Bool
    let position: RemoteAircraftPosition?

    var address: String { String(format: "%06X", id) }
    var title: String { callsign ?? address }

    var valid: Bool {
        if let callsign {
            guard (1...8).contains(callsign.utf8.count),
                  callsign.utf8.allSatisfy({ $0 == 32 || (48...57).contains($0) || (65...90).contains($0) })
            else { return false }
        }
        return (1..<0xFF_FFFF).contains(id) && abs(lastSeen.timeIntervalSince1970) < 4_000_000_000
            && (altitudeFeet.map { (-1_000...51_000).contains($0) } ?? true)
            && (groundSpeedKnots.map { (0...6_000).contains($0) } ?? true)
            && (trueTrackDegrees.map { (0..<360).contains($0) } ?? true)
            && (verticalRateFeetPerMinute.map { (-32_640...32_640).contains($0) } ?? true)
            && (position?.valid ?? true)
    }
}

struct RemoteAircraftState: Codable, Equatable, Sendable {
    let running: Bool
    let receiving: Bool
    let canStop: Bool
    let receiver: String
    let status: String
    let receivers: [RemoteAircraftReceiver]
    let messages: Int
    let tracks: [RemoteAircraftTrack]

    var valid: Bool {
        guard running ? receivers.isEmpty : (!receiving && !canStop),
              receiving || (tracks.isEmpty && messages == 0) else { return false }
        return receiver.utf8.count <= 320 && status.utf8.count <= 2048 && messages >= 0
            && receivers.count <= 40 && Set(receivers.map(\.id)).count == receivers.count
            && receivers.allSatisfy { !$0.id.isEmpty && $0.id.utf8.count <= 512 && $0.name.utf8.count <= 320 }
            && tracks.count <= 512 && Set(tracks.map(\.id)).count == tracks.count
            && tracks.allSatisfy(\.valid)
    }
}
