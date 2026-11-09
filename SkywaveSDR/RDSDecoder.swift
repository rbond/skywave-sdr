import Foundation

struct RDSInfo: Sendable {
    var station = ""
    var text = ""
    var pi: UInt16?
    var groups = 0
    var receiving = false
}

/// A CRC-checked group synchronizer. Never repairs or publishes damaged blocks.
struct RDSGroupSynchronizer {
    private var window: UInt32 = 0
    private var pending: [UInt16] = []
    private var remaining = 0
    private var aligned = false
    static let offsets: [UInt32] = [0x0FC, 0x198, 0x168, 0x1B4]
    static func remainder(_ value: UInt32) -> UInt32 {
        var work = value
        for bit in stride(from: 25, through: 10, by: -1) {
            if work & (1 << bit) != 0 { work ^= 0x5B9 << (bit - 10) }
        }
        return work & 0x3FF
    }
    mutating func push(_ bit: Bool) -> [UInt16]? {
        window = ((window << 1) | (bit ? 1 : 0)) & 0x3FFFFFF
        if aligned || !pending.isEmpty {
            remaining -= 1
            guard remaining == 0 else { return nil }
            let index = pending.count
            let expected: UInt32 = index == 2 && pending[1] & 0x0800 != 0 ? 0x350 : Self.offsets[index]
            if Self.remainder(window) == expected {
                pending.append(UInt16(window >> 10))
                remaining = 26
                if pending.count == 4 {
                    let group = pending
                    aligned = true
                    pending.removeAll(keepingCapacity: true)
                    return group
                }
                return nil
            }
            pending.removeAll(keepingCapacity: true)
            aligned = false
        }
        if Self.remainder(window) == Self.offsets[0] {
            pending = [UInt16(window >> 10)]
            remaining = 26
        }
        return nil
    }
}

struct RDSMetadata {
    private(set) var info = RDSInfo()
    private var ps = [UInt8](repeating: 32, count: 8)
    private var psCandidate = [UInt16?](repeating: nil, count: 4)
    private var psConfirmed = [Bool](repeating: false, count: 4)
    private var radioText = [UInt8](repeating: 32, count: 64)
    private var textSegments: Set<Int> = []
    private var textFlag: UInt16?
    private var textVersion: Bool?
    private static func display(_ bytes: [UInt8]) -> String {
        // Basic Latin first. Extended RDS repertoire will be mapped separately.
        String(bytes.map { Character(UnicodeScalar(($0 >= 32 && $0 <= 126) ? $0 : 32)) }).trimmingCharacters(in: .whitespaces)
    }
    mutating func accept(_ group: [UInt16]) {
        guard group.count == 4 else { return }
        if info.pi != group[0] { self = RDSMetadata(); info.pi = group[0] }
        info.groups += 1
        info.receiving = true
        let b = group[1], type = Int(b >> 12), versionB = b & 0x0800 != 0
        if type == 0 {
            let segment = Int(b & 3), pair = group[3]
            if psCandidate[segment] == pair {
                ps[segment*2] = UInt8(pair >> 8); ps[segment*2+1] = UInt8(pair & 255)
                psConfirmed[segment] = true
                if psConfirmed.allSatisfy({ $0 }) { info.station = Self.display(ps) }
            } else {
                psCandidate[segment] = pair
                psConfirmed[segment] = false
            }
        } else if type == 2 {
            let flag = b & 0x10
            if flag != textFlag || versionB != textVersion {
                radioText = [UInt8](repeating: 32, count: 64)
                textSegments.removeAll(); info.text = ""
                textFlag = flag; textVersion = versionB
            }
            let segment = Int(b & 15), width = versionB ? 2 : 4
            let chars = versionB ? [UInt8(group[3] >> 8), UInt8(group[3] & 255)] : [UInt8(group[2] >> 8), UInt8(group[2] & 255), UInt8(group[3] >> 8), UInt8(group[3] & 255)]
            for i in chars.indices { radioText[segment*width+i] = chars[i] }
            textSegments.insert(segment)
            let limit = versionB ? 32 : 64
            let end = radioText[..<limit].firstIndex(of: 13) ?? limit
            let lastSegment = end == limit ? limit/width-1 : end/width
            if (0...lastSegment).allSatisfy({ textSegments.contains($0) }) {
                info.text = Self.display(Array(radioText[..<end]))
            }
        }
    }
}

/// Differential biphase detection at multiple timing phases avoids a dependence on
/// stereo-pilot lock. Complex differential decisions tolerate carrier phase ambiguity.
private struct RDSTimingLane {
    var clock: Double
    private var sumI: Float = 0, sumQ: Float = 0
    private var previousI: Float = 0, previousQ: Float = 0
    private var hasPrevious = false
    private var synchronizer = RDSGroupSynchronizer()
    init(phase: Double) { clock = phase }
    mutating func push(i: Float, q: Float) -> [UInt16]? {
        let step = 1187.5 / 16000.0
        var left = step
        var group: [UInt16]?
        while left > 1e-10 {
            let boundary = clock < 0.5 ? 0.5 : 1.0
            let amount = min(left, boundary-clock)
            let weight = Float(amount) * (clock < 0.5 ? 1 : -1)
            sumI += i*weight; sumQ += q*weight
            clock += amount; left -= amount
            if clock >= 1 - 1e-10 {
                if hasPrevious { group = synchronizer.push(sumI*previousI + sumQ*previousQ < 0) }
                previousI = sumI; previousQ = sumQ; hasPrevious = true
                sumI = 0; sumQ = 0; clock = 0
            }
        }
        return group
    }
}

struct RDSDecoder {
    private static let filter = FMDemodulator.taps(count: 257, cutoff: 2400, rate: 256_000)
    private static let cosine = (0..<256).map { Float(cos(2 * Double.pi * 57 * Double($0) / 256)) }
    private static let sine = (0..<256).map { Float(-sin(2 * Double.pi * 57 * Double($0) / 256)) }
    private var iRing = [Float](repeating: 0, count: 257)
    private var qRing = [Float](repeating: 0, count: 257)
    private var position = 0, oscillator = 0, decimation = 0
    private var lanes = (0..<32).map { RDSTimingLane(phase: Double($0)/32) }
    private var metadata = RDSMetadata()
    private var sampleNumber = 0, lastGroup = -160_000
    private var lastWords: [UInt16] = []
    private var lastWordsTime = -160_000
    var info: RDSInfo {
        var result = metadata.info
        result.receiving = sampleNumber - lastGroup < 160_000
        return result
    }
    mutating func push(_ mpx: Float) {
        iRing[position] = mpx * Self.cosine[oscillator]
        qRing[position] = mpx * Self.sine[oscillator]
        oscillator = (oscillator+1) % 256
        position = (position+1) % 257
        decimation += 1
        guard decimation == 16 else { return }
        decimation = 0
        var i: Float = 0, q: Float = 0
        for k in Self.filter.indices {
            let index = (position+256-k) % 257
            i += Self.filter[k]*iRing[index]; q += Self.filter[k]*qRing[index]
        }
        sampleNumber += 1
        for lane in lanes.indices {
            if let group = lanes[lane].push(i: i, q: q) {
                lastGroup = sampleNumber
                // Adjacent timing hypotheses decode the same physical group.
                if group != lastWords || sampleNumber-lastWordsTime > 800 {
                    metadata.accept(group); lastWords = group; lastWordsTime = sampleNumber
                }
            }
        }
    }
}
