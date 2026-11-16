import Foundation

struct AircraftPosition: Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    let receivedAt: Date

    func distance(to other: Self) -> Double {
        let radians = Double.pi / 180
        let lat = (other.latitude - latitude) * radians
        let lon = (other.longitude - longitude) * radians
        let a = pow(sin(lat / 2), 2) + cos(latitude * radians) * cos(other.latitude * radians) * pow(sin(lon / 2), 2)
        return 12_742_000 * asin(min(1, sqrt(max(0, a))))
    }
}

struct AircraftTrack: Identifiable, Sendable {
    let id: UInt32
    var callsign: String?
    var altitudeFeet: Int?
    var altitudeIsGNSS = false
    var groundSpeedKnots: Double?
    var trueTrackDegrees: Double?
    var verticalRateFeetPerMinute: Int?
    var verticalRateIsGNSS = false
    var lastSeen: Date
    var position: AircraftPosition?
    var trail: [AircraftPosition] = []

    var address: String { String(format: "%06X", id) }
    var title: String { callsign ?? address }

    mutating func clearVelocity() {
        groundSpeedKnots = nil
        trueTrackDegrees = nil
        verticalRateFeetPerMinute = nil
        verticalRateIsGNSS = false
    }
}

/// 1090ES pulse-position demodulation and CRC-checked aircraft tracking.
/// Framing and message fields follow ICAO Doc 9871, with airborne CPR pairing
/// and coordinate checks based on the geometry described by NASA Langley CPR*.
struct AircraftSignalDecoder {
    static let frequency: UInt32 = 1_090_000_000
    private static let frameSamples = 16 + 112 * 2
    private static let maximumTracks = 512

    private struct Entry {
        var track: AircraftTrack
        var even: CPR?
        var odd: CPR?
        var velocityReceivedAt: Date?
    }

    private struct CPR {
        let latitude: Double
        let longitude: Double
        let receivedAt: Date
    }

    private var aircraft: [UInt32: Entry] = [:]
    private var tail: [Int] = []
    private var powers: [Int] = []
    private var frame = [UInt8](repeating: 0, count: 14)
    private(set) var messageCount = 0

    mutating func ingest(_ bytes: [UInt8], now: Date) {
        preparePowers(sampleCount: bytes.count / 2)
        for index in stride(from: 0, to: bytes.count - (bytes.count % 2), by: 2) {
            let i = Int(bytes[index]) - 128
            let q = Int(bytes[index + 1]) - 128
            powers.append(i * i + q * q)
        }
        decodePowers(now: now)
    }

    mutating func ingestSigned16(_ bytes: UnsafeRawBufferPointer, now: Date) {
        let count = bytes.count / 4
        preparePowers(sampleCount: count)
        for index in stride(from: 0, to: count * 4, by: 4) {
            let i = Int(bytes.loadUnaligned(fromByteOffset: index, as: Int16.self))
            let q = Int(bytes.loadUnaligned(fromByteOffset: index + 2, as: Int16.self))
            powers.append(i * i + q * q)
        }
        decodePowers(now: now)
    }

    private mutating func preparePowers(sampleCount: Int) {
        powers.removeAll(keepingCapacity: true)
        powers.reserveCapacity(tail.count + sampleCount)
        powers.append(contentsOf: tail)
    }

    private mutating func decodePowers(now: Date) {
        var cursor = 0
        while cursor + Self.frameSamples <= powers.count {
            if looksLikePreamble(at: cursor), readFrame(at: cursor) {
                acceptFrame(now: now)
                cursor += Self.frameSamples
            } else {
                cursor += 1
            }
        }
        // Unprocessed samples may contain the start of a packet straddling a USB block.
        tail = Array(powers[cursor...])
    }

    mutating func tracks(now: Date) -> [AircraftTrack] {
        aircraft = aircraft.filter { now.timeIntervalSince($0.value.track.lastSeen) <= 90 }
        return aircraft.values.map { entry in
            var track = entry.track
            if let position = track.position, now.timeIntervalSince(position.receivedAt) > 45 {
                track.position = nil
                track.trail = []
            }
            if let received = entry.velocityReceivedAt, now.timeIntervalSince(received) > 15 {
                track.clearVelocity()
            }
            return track
        }.sorted { $0.id < $1.id }
    }

    private func looksLikePreamble(at index: Int) -> Bool {
        // Four half-microsecond pulses at 0, 1, 3.5, and 4.5 microseconds.
        let first = powers[index]
        guard first > powers[index + 1] else { return false }
        let second = powers[index + 2]
        let third = powers[index + 7]
        let fourth = powers[index + 9]
        guard second > powers[index + 3],
              third > powers[index + 6], fourth > powers[index + 8],
              fourth > powers[index + 10] else { return false }
        let quiet = (powers[index + 4] + powers[index + 5] + powers[index + 11] +
                     powers[index + 12] + powers[index + 13] + powers[index + 14] + powers[index + 15]) / 7
        return min(first, second, third, fourth) > max(8, quiet * 2)
    }

    private mutating func readFrame(at index: Int) -> Bool {
        let dataStart = index + 16
        for byte in frame.indices {
            var value: UInt8 = 0
            for bit in 0..<8 {
                let sample = dataStart + (byte * 8 + bit) * 2
                value <<= 1
                if powers[sample] > powers[sample + 1] { value |= 1 }
            }
            frame[byte] = value
            if byte == 0 {
                let format = value >> 3
                // DF17 is a Mode S extended squitter. DF18 CF0 is direct ADS-B
                // with an ICAO address from a device that is not a transponder.
                guard format == 17 || value == 0x90 else { return false }
            }
        }

        // Mode S generator x^24 + x^23 + ... + x^12 + x^10 + x^3 + 1.
        var remainder: UInt32 = 0
        for byte in frame {
            for bit in (0..<8).reversed() {
                let high = remainder & 0x80_0000 != 0
                remainder = ((remainder << 1) | UInt32((byte >> bit) & 1)) & 0xFF_FFFF
                if high { remainder ^= 0xFF_F409 }
            }
        }
        return remainder == 0
    }

    private mutating func acceptFrame(now: Date) {
        let address = UInt32(frame[1]) << 16 | UInt32(frame[2]) << 8 | UInt32(frame[3])
        guard address != 0 && address != 0xFF_FFFF else { return }
        messageCount += 1
        if aircraft[address] == nil && aircraft.count >= Self.maximumTracks,
           let oldest = aircraft.min(by: { $0.value.track.lastSeen < $1.value.track.lastSeen }) {
            aircraft.removeValue(forKey: oldest.key)
        }
        var entry = aircraft[address] ?? Entry(track: AircraftTrack(id: address, lastSeen: now))
        entry.track.lastSeen = now
        let type = frame[4] >> 3
        if (1...4).contains(type) {
            entry.track.callsign = callsign() ?? entry.track.callsign
        } else if type == 19 {
            let subtype = frame[4] & 7
            if (1...4).contains(subtype) {
                decodeVelocity(subtype: subtype, track: &entry.track)
                entry.velocityReceivedAt = now
            }
        } else if (9...18).contains(type) || (20...22).contains(type) {
            let encodedAltitude = Int(frame[5]) << 4 | Int(frame[6] >> 4)
            if type >= 20, encodedAltitude != 0 {
                entry.track.altitudeFeet = Int((Double(encodedAltitude) / 0.3048).rounded())
                entry.track.altitudeIsGNSS = true
            } else if type < 20, encodedAltitude & 0x10 != 0 {
                let steps = (encodedAltitude & 0xFE0) >> 1 | (encodedAltitude & 0xF)
                entry.track.altitudeFeet = steps * 25 - 1_000
                entry.track.altitudeIsGNSS = false
            }

            let odd = frame[6] & 0x04 != 0
            let latitude = Int(frame[6] & 3) << 15 | Int(frame[7]) << 7 | Int(frame[8] >> 1)
            let longitude = Int(frame[8] & 1) << 16 | Int(frame[9]) << 8 | Int(frame[10])
            let cpr = CPR(latitude: Double(latitude) / 131_072, longitude: Double(longitude) / 131_072, receivedAt: now)
            if odd { entry.odd = cpr } else { entry.even = cpr }

            if let even = entry.even, let oddFrame = entry.odd,
               let position = Self.decodePosition(even: even, odd: oddFrame, newestIsOdd: odd) {
                Self.record(position: position, on: &entry.track)
            }
        } else if (5...8).contains(type) {
            // Surface CPR needs a local reference. Discard any lingering airborne position.
            entry.even = nil
            entry.odd = nil
            entry.track.position = nil
            entry.track.trail = []
            entry.track.altitudeFeet = nil
            entry.track.clearVelocity()
            entry.velocityReceivedAt = nil
        }
        aircraft[address] = entry
    }

    private func decodeVelocity(subtype: UInt8, track: inout AircraftTrack) {
        track.clearVelocity()
        // ICAO Doc 9871 Table A-2-9. Subtypes 3/4 carry airspeed and heading,
        // so only subtypes 1/2 provide a ground vector and true track.
        if subtype <= 2 {
            let eastCode = Int(frame[5] & 3) << 8 | Int(frame[6])
            let northCode = Int(frame[7] & 0x7F) << 3 | Int(frame[8] >> 5)
            if (1..<1023).contains(eastCode), (1..<1023).contains(northCode) {
                let scale: Double = subtype == 2 ? 4 : 1
                let east = Double(eastCode - 1) * scale * (frame[5] & 4 == 0 ? 1 : -1)
                let north = Double(northCode - 1) * scale * (frame[7] & 0x80 == 0 ? 1 : -1)
                let speed = hypot(east, north)
                track.groundSpeedKnots = speed
                if speed > 0 {
                    let degrees = atan2(east, north) * 180 / .pi
                    track.trueTrackDegrees = degrees < 0 ? degrees + 360 : degrees
                }
            }
        }

        let verticalCode = Int(frame[8] & 7) << 6 | Int(frame[9] >> 2)
        // Zero means missing, and all ones denotes a rate outside the exact range.
        if (1..<511).contains(verticalCode) {
            track.verticalRateFeetPerMinute = (verticalCode - 1) * 64 * (frame[8] & 8 == 0 ? 1 : -1)
            track.verticalRateIsGNSS = frame[8] & 0x10 == 0
        }
    }

    private func callsign() -> String? {
        var packed: UInt64 = 0
        for byte in frame[5...10] { packed = (packed << 8) | UInt64(byte) }
        var characters: [UInt8] = []
        for index in (0..<8).reversed() {
            let code = UInt8((packed >> (index * 6)) & 0x3F)
            switch code {
            case 1...26: characters.append(code + 64)
            case 32: characters.append(32)
            case 48...57: characters.append(code)
            default: return nil
            }
        }
        let callsign = String(decoding: characters, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return callsign.isEmpty ? nil : callsign
    }

    private static func decodePosition(even: CPR, odd: CPR, newestIsOdd: Bool) -> AircraftPosition? {
        guard abs(even.receivedAt.timeIntervalSince(odd.receivedAt)) <= 10 else { return nil }
        let latitudeZone = Int(floor(59 * even.latitude - 60 * odd.latitude + 0.5))
        let latEven = wrapLatitude(6 * (Double(modulo(latitudeZone, 60)) + even.latitude))
        let latOdd = wrapLatitude((360.0 / 59) * (Double(modulo(latitudeZone, 59)) + odd.latitude))
        guard abs(latEven) <= 90, abs(latOdd) <= 90 else { return nil }
        let nl = longitudeZones(latEven)
        guard nl == longitudeZones(latOdd) else { return nil }
        let selected = newestIsOdd ? odd : even
        let longitudeZone = Int(floor(even.longitude * Double(nl - 1) - odd.longitude * Double(nl) + 0.5))
        let zones = max(nl - (newestIsOdd ? 1 : 0), 1)
        let longitude = (360.0 / Double(zones)) * (Double(modulo(longitudeZone, zones)) + selected.longitude)
        return AircraftPosition(latitude: newestIsOdd ? latOdd : latEven,
                                longitude: longitude >= 180 ? longitude - 360 : longitude,
                                receivedAt: selected.receivedAt)
    }

    private static func record(position: AircraftPosition, on track: inout AircraftTrack) {
        if let previous = track.position {
            let elapsed = position.receivedAt.timeIntervalSince(previous.receivedAt)
            guard elapsed >= 0 else { return }
            // Reject gross CPR aliases that are incompatible with an existing recent trail.
            if elapsed <= 60, position.distance(to: previous) > max(10_000, elapsed * 450 + 2_000) { return }
            if elapsed > 60 { track.trail.removeAll() }
        }
        track.position = position
        if track.trail.last.map({ position.receivedAt.timeIntervalSince($0.receivedAt) >= 4 }) ?? true {
            track.trail.append(position)
        }
        track.trail = Array(track.trail.suffix(75))
    }

    private static func longitudeZones(_ latitude: Double) -> Int {
        let absolute = abs(latitude)
        if absolute == 0 { return 59 }
        if absolute == 87 { return 2 }
        if absolute > 87 { return 1 }
        let cosine = cos(absolute * .pi / 180)
        let ratio = 1 - (1 - cos(.pi / 30)) / (cosine * cosine)
        return min(59, Int(floor(2 * .pi / acos(max(-1, min(1, ratio))))))
    }

    private static func wrapLatitude(_ latitude: Double) -> Double { latitude >= 270 ? latitude - 360 : latitude }

    private static func modulo(_ value: Int, _ modulus: Int) -> Int {
        let remainder = value % modulus
        return remainder >= 0 ? remainder : remainder + modulus
    }
}
