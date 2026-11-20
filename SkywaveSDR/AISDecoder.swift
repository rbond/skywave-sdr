import Foundation

struct AISPosition: Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    let receivedAt: Date
}

struct AISVessel: Identifiable, Sendable {
    let id: UInt32
    var lastSeen: Date
    var channel: String
    var position: AISPosition?
    var trail: [AISPosition] = []
    var name: String?
    var callsign: String?
    var destination: String?
    var imo: Int?
    var shipType: Int?
    var transponder: String?
    var navigationStatus: Int?
    var speed: Double?
    var course: Double?
    var heading: Int?

    var mmsi: String { String(format: "%09d", id) }
    var title: String { name ?? callsign ?? mmsi }
}

/// ITU-R M.1371 AIS channels share one 230.4 kHz RTL capture. Each channel
/// is mixed down, filtered and reduced to eight samples per GMSK symbol.
struct AISSignalDecoder {
    static let frequency: UInt32 = 162_000_000
    static let sampleRate: UInt32 = 230_400
    private static let mixer: [(cosine: Float, sine: Float)] = (0..<1152).map { index in
        let angle = Double(index) * 2 * .pi * 125 / 1152
        return (Float(cos(angle)), Float(sin(angle)))
    }

    private var a = AISChannel()
    private var b = AISChannel()
    private var sample = 0
    private var phase = 0
    private var vessels: [UInt32: AISVessel] = [:]
    private(set) var channelCounts = [0, 0]
    var messageCount: Int { channelCounts[0] + channelCounts[1] }

    mutating func ingest(_ bytes: [UInt8], now: Date) {
        for index in stride(from: 0, to: bytes.count - bytes.count % 2, by: 2) {
            let i = Float(bytes[index]) - 127.5
            let q = Float(bytes[index + 1]) - 127.5
            let (c, s) = Self.mixer[phase]
            let reduce = sample % 3 == 0
            if let payload = a.push(i: i * c - q * s, q: i * s + q * c, reduce: reduce, sample: sample) {
                channelCounts[0] += 1
                accept(payload, channel: "A", now: now)
            }
            if let payload = b.push(i: i * c + q * s, q: q * c - i * s, reduce: reduce, sample: sample) {
                channelCounts[1] += 1
                accept(payload, channel: "B", now: now)
            }
            sample += 1
            phase += 1
            if phase == Self.mixer.count { phase = 0 }
        }
    }

    mutating func tracks(now: Date) -> [AISVessel] {
        vessels = vessels.filter { now.timeIntervalSince($0.value.lastSeen) < 1_800 }
        return vessels.values.map { vessel in
            var current = vessel
            if let position = current.position, now.timeIntervalSince(position.receivedAt) >= 900 {
                current.position = nil
                current.trail = []
                current.speed = nil
                current.course = nil
                current.heading = nil
                current.navigationStatus = nil
            }
            return current
        }.sorted { $0.id < $1.id }
    }

    fileprivate mutating func acceptDetected(_ payload: [UInt8], channel: Int, now: Date) {
        guard (0...1).contains(channel) else { return }
        channelCounts[channel] += 1
        accept(payload, channel: channel == 0 ? "A" : "B", now: now)
    }

    private mutating func accept(_ payload: [UInt8], channel: String, now: Date) {
        let fields = AISFields(bytes: payload)
        guard let type = fields.number(0, 6), let id = fields.number(8, 30),
              (1...999_999_999).contains(id) else { return }
        let minimumBits: Int
        switch type {
        case 1...3, 18: minimumBits = 168
        case 5: minimumBits = 424
        case 19: minimumBits = 312
        case 24: minimumBits = 160
        default: return
        }
        guard payload.count * 8 >= minimumBits else { return }
        let mmsi = UInt32(id)
        var vessel = vessels[mmsi] ?? AISVessel(id: mmsi, lastSeen: now, channel: channel)
        vessel.lastSeen = now
        vessel.channel = channel
        switch type {
        case 1...3:
            vessel.transponder = "Class A"
            vessel.navigationStatus = fields.number(38, 4).flatMap { $0 < 15 ? $0 : nil }
            Self.position(fields, speed: 50, longitude: 61, on: &vessel, now: now)
        case 5:
            vessel.transponder = "Class A"
            vessel.imo = fields.number(40, 30).flatMap { (1_000_000...9_999_999).contains($0) ? $0 : nil } ?? vessel.imo
            vessel.callsign = fields.text(70, 7) ?? vessel.callsign
            vessel.name = fields.text(112, 20) ?? vessel.name
            vessel.shipType = fields.number(232, 8).flatMap { $0 > 0 ? $0 : nil } ?? vessel.shipType
            vessel.destination = fields.text(302, 20) ?? vessel.destination
        case 18, 19:
            vessel.transponder = "Class B"
            Self.position(fields, speed: 46, longitude: 57, on: &vessel, now: now)
            if type == 19 {
                vessel.name = fields.text(143, 20) ?? vessel.name
                vessel.shipType = fields.number(263, 8).flatMap { $0 > 0 ? $0 : nil } ?? vessel.shipType
            }
        case 24:
            switch fields.number(38, 2) {
            case 0:
                vessel.name = fields.text(40, 20) ?? vessel.name
            case 1 where payload.count >= 21:
                vessel.shipType = fields.number(40, 8).flatMap { $0 > 0 ? $0 : nil } ?? vessel.shipType
                vessel.callsign = fields.text(90, 7) ?? vessel.callsign
            default: return
            }
        default: return
        }

        if vessels[mmsi] == nil && vessels.count >= 1_024,
           let oldest = vessels.min(by: { $0.value.lastSeen < $1.value.lastSeen }) {
            vessels.removeValue(forKey: oldest.key)
        }
        vessels[mmsi] = vessel
    }

    private static func position(_ fields: AISFields, speed: Int, longitude: Int, on vessel: inout AISVessel, now: Date) {
        vessel.speed = fields.number(speed, 10).flatMap { $0 < 1_023 ? Double($0) / 10 : nil }
        vessel.course = fields.number(longitude + 55, 12).flatMap { $0 < 3_600 ? Double($0) / 10 : nil }
        vessel.heading = fields.number(longitude + 67, 9).flatMap { $0 < 360 ? $0 : nil }
        guard let lon = fields.signed(longitude, 28), let lat = fields.signed(longitude + 28, 27),
              (-108_000_000...108_000_000).contains(lon), (-54_000_000...54_000_000).contains(lat) else { return }
        let point = AISPosition(latitude: Double(lat) / 600_000, longitude: Double(lon) / 600_000, receivedAt: now)
        if let previous = vessel.position, now.timeIntervalSince(previous.receivedAt) >= 900 { vessel.trail = [] }
        if vessel.trail.last?.latitude != point.latitude || vessel.trail.last?.longitude != point.longitude {
            vessel.trail.append(point)
            if vessel.trail.count > 48 { vessel.trail.removeFirst(vessel.trail.count - 48) }
        }
        vessel.position = point
    }
}

/// 48 kHz discriminator/Detect input: five timing phases for 9600-baud AIS.
/// The existing CRC-checked HDLC and vessel parser are shared with the SDR path.
final class AISDetectedAudioDecoder: @unchecked Sendable {
    private let lock = NSLock()
    private let channel: Int
    private var decoder = AISSignalDecoder()
    private var frames = Array(repeating: HDLCFrameDecoder(requireTraining: true), count: 15)
    private var sample = 0
    private var previous: Float = 0
    private var mean: Float = 0
    private var amplitude: Float = 0.1
    private var lastPayload: [UInt8] = []
    private var lastFrame = -1_000

    init(channel: Int) { precondition((0...1).contains(channel)); self.channel = channel }

    func append(_ samples: [Float], at date: Date) {
        lock.lock(); defer { lock.unlock() }
        for raw in samples {
            let value = raw.isFinite ? max(-1, min(1, raw)) : 0
            let filtered = (value + previous) * 0.5
            previous = value
            mean += (filtered - mean) * 0.002
            amplitude += (abs(filtered - mean) - amplitude) * 0.002
            let offset = (sample % 5) * 3
            for index in 0..<3 {
                let threshold = mean + Float(index - 1) * amplitude * 0.15
                if let payload = frames[offset + index].push(mark: filtered > threshold),
                   sample - lastFrame > 24 || payload != lastPayload {
                    decoder.acceptDetected(payload, channel: channel, now: date)
                    lastPayload = payload; lastFrame = sample
                }
            }
            sample += 1
        }
    }

    func snapshot(at date: Date) -> (vessels: [AISVessel], counts: [Int]) {
        lock.lock(); defer { lock.unlock() }
        return (decoder.tracks(now: date), decoder.channelCounts)
    }
}

private struct AISFields {
    let bytes: [UInt8]

    func number(_ start: Int, _ count: Int) -> Int? {
        guard start + count <= bytes.count * 8 else { return nil }
        var result = 0
        for bit in start..<start + count {
            result = (result << 1) | Int((bytes[bit / 8] >> (7 - bit % 8)) & 1)
        }
        return result
    }

    func signed(_ start: Int, _ count: Int) -> Int? {
        number(start, count).map { $0 & (1 << (count - 1)) == 0 ? $0 : $0 - (1 << count) }
    }

    func text(_ start: Int, _ characters: Int) -> String? {
        guard start + 6 * characters <= bytes.count * 8 else { return nil }
        var text: [UInt8] = []
        for index in 0..<characters {
            guard let value = number(start + index * 6, 6), value != 0 else { break }
            text.append(UInt8(value < 32 ? value + 64 : value))
        }
        let trimmed = String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private struct AISChannel {
    private static let tapCount = 63
    private static let taps: [Float] = {
        let middle = Double(tapCount - 1) / 2
        let cutoff = 11_000.0 / Double(AISSignalDecoder.sampleRate)
        return (0..<tapCount).map { index in
            let offset = Double(index) - middle
            let ideal = offset == 0 ? 2 * cutoff : sin(2 * .pi * cutoff * offset) / (.pi * offset)
            return Float(ideal * (0.54 - 0.46 * cos(2 * .pi * Double(index) / Double(tapCount - 1))))
        }
    }()
    // A bank of timing phases handles bursts without assuming packet alignment.
    // The three slicer levels also tolerate modest carrier error on either channel.
    private static let thresholds: [Float] = [-0.058, 0, 0.058]
    private var decoders = Array(repeating: HDLCFrameDecoder(requireTraining: true), count: 8 * thresholds.count)
    private var iRing = [Float](repeating: 0, count: tapCount * 2)
    private var qRing = [Float](repeating: 0, count: tapCount * 2)
    private var ring = 0
    private var symbolPhase = 0
    private var previousI: Float = 0
    private var previousQ: Float = 0
    private var previousAngle: Float = 0
    private var lastPayload: [UInt8] = []
    private var lastFrameSample = -1_000

    mutating func push(i: Float, q: Float, reduce: Bool, sample: Int) -> [UInt8]? {
        iRing[ring] = i; iRing[ring + Self.tapCount] = i
        qRing[ring] = q; qRing[ring + Self.tapCount] = q
        ring += 1
        if ring == Self.tapCount { ring = 0 }
        guard reduce else { return nil }

        var real: Float = 0
        var imaginary: Float = 0
        for index in 0..<Self.tapCount {
            let tap = Self.taps[index]
            real += tap * iRing[ring + index]
            imaginary += tap * qRing[ring + index]
        }
        let angle = atan2(imaginary * previousI - real * previousQ, real * previousI + imaginary * previousQ)
        previousI = real
        previousQ = imaginary
        let value = (angle + previousAngle) / 2
        previousAngle = angle

        let decoderOffset = symbolPhase * Self.thresholds.count
        symbolPhase = (symbolPhase + 1) % 8
        var frame: [UInt8]?
        for (index, threshold) in Self.thresholds.enumerated() {
            if let payload = decoders[decoderOffset + index].push(mark: value > threshold),
               sample - lastFrameSample > 24 || lastPayload != payload {
                lastPayload = payload
                lastFrameSample = sample
                frame = payload
            }
        }
        return frame
    }
}

/// Streaming NRZI and HDLC framing shared by AIS and AX.25 packet radio.
struct HDLCFrameDecoder {
    let requireTraining: Bool
    private var previous = false
    private var sync: UInt32 = 0
    private var collecting = false
    private var frame: [UInt8] = []

    init(requireTraining: Bool) { self.requireTraining = requireTraining }

    mutating func push(mark: Bool) -> [UInt8]? {
        let bit: UInt8 = mark == previous ? 1 : 0
        previous = mark
        sync = ((sync << 1) | UInt32(bit)) & 0xFF_FFFF
        if collecting {
            frame.append(bit)
            if sync & 0xFF == 0x7E, frame.count >= 8 {
                collecting = !requireTraining
                let payload = Self.unpack(frame.dropLast(8))
                frame.removeAll(keepingCapacity: true)
                return payload
            }
            // Bound memory if a corrupt burst never delivers a closing flag.
            if frame.count > (requireTraining ? 1_280 : 3_200) { collecting = false }
        }
        if !collecting, sync & 0xFF == 0x7E {
            let training = sync >> 8
            if !requireTraining || min((training ^ 0x5555).nonzeroBitCount, (training ^ 0xAAAA).nonzeroBitCount) <= 2 {
                frame.removeAll(keepingCapacity: true)
                collecting = true
            }
        }
        return nil
    }

    private static func unpack(_ bits: ArraySlice<UInt8>) -> [UInt8]? {
        var bytes: [UInt8] = []
        var ones = 0
        var index = 0
        var byte: UInt8 = 0
        for bit in bits {
            if ones == 5 {
                guard bit == 0 else { return nil }
                ones = 0
                continue
            }
            ones = bit == 0 ? 0 : ones + 1
            byte |= bit << index
            index += 1
            if index == 8 {
                bytes.append(byte)
                byte = 0
                index = 0
            }
        }
        guard index == 0, bytes.count >= 7 else { return nil }
        // HDLC CRC-16, reflected polynomial 0x8408 and complement at transmission.
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0x8408) }
        }
        guard crc == 0xF0B8 else { return nil }
        return Array(bytes.dropLast(2))
    }
}
