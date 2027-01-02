import Foundation

// Generate continuous-phase audio independently of the decoder's mode tables.
// Timings in ms from https://www.classicsstv.com/downloads/daytonpaper.pdf
private struct Signal {
    let rate: Double
    var offset = 0.0
    var samples = [Float]()
    var end = 0.0
    var phase = 0.0
    var random: UInt32 = 321

    mutating func tone(_ hz: Double, _ ms: Double) {
        let step = 2 * Double.pi * (hz + offset) / rate
        end += ms * rate / 1000
        while samples.count < Int(end.rounded()) {
            random = random &* 1_664_525 &+ 1_013_904_223
            let noise = Float(Int32(bitPattern: random)) / Float(Int32.max)
            samples.append(0.5 * Float(sin(phase)) + 0.003 * noise)
            phase += step
        }
    }

    mutating func header(_ code: Int, badParity: Bool = false) {
        tone(825, 37.31) // Neither an input block boundary nor a whole millisecond.
        tone(1900, 300)
        tone(1200, 10)
        tone(1900, 300)
        tone(1200, 30)
        for bit in 0..<7 { tone(code & (1 << bit) == 0 ? 1300 : 1100, 30) }
        tone(code.nonzeroBitCount.isMultiple(of: 2) != badParity ? 1300 : 1100, 30)
        tone(1200, 30)
    }

    mutating func halves(_ left: Double, _ right: Double, _ ms: Double) {
        tone(1500 + left * 800 / 255, ms / 2)
        tone(1500 + right * 800 / 255, ms / 2)
    }

    mutating func robot36(line: Int) {
        let even = line.isMultiple(of: 2)
        tone(1200, 9)
        tone(1500, 3)
        halves(81, 41, 88) // BT.601 red and blue bars
        tone(even ? 1500 : 2300, 4.5)
        tone(1900, 1.5)
        if even { halves(240, 110, 44) } else { halves(90, 240, 44) }
    }

    mutating func robot72() {
        tone(1200, 9)
        tone(1500, 3)
        halves(81, 41, 138)
        tone(1500, 4.5)
        tone(1900, 1.5)
        halves(240, 110, 69)
        tone(2300, 4.5)
        tone(1900, 1.5)
        halves(90, 240, 69)
    }

    mutating func pdPair(scan: Double, sync: Bool = true) {
        if sync { tone(1200, 20) }
        tone(1500, 2.08)
        halves(81, 41, scan)
        halves(240, 110, scan)
        halves(90, 240, scan)
        halves(16, 16, scan)
    }

    mutating func rgb(scottie: Bool, scan: Double, red: Double) {
        let separator = scottie ? 1.5 : 0.572
        if !scottie { tone(1200, 4.862) }
        tone(1500, separator)
        halves(255, 0, scan)
        tone(1500, separator)
        halves(0, 128, scan)
        if scottie { tone(1200, 9) }
        tone(1500, separator)
        halves(red, 255, scan)
        if !scottie { tone(1500, separator) }
    }

    func feed(_ decoder: SSTVDecoder, skipping: Int = 0) {
        for i in stride(from: skipping, to: samples.count, by: 997) {
            decoder.feed(Array(samples[i..<min(i + 997, samples.count)]), sampleRate: rate)
        }
    }

    func decode(manualMode: SSTVMode? = nil, skipping: Int = 0) -> SSTVFrame? {
        let decoder = SSTVDecoder(manualMode: manualMode)
        feed(decoder, skipping: skipping)
        return decoder.frame
    }
}

private func mode(_ vis: Int) -> SSTVMode {
    guard let result = SSTVMode.supported.first(where: { $0.vis == vis }) else {
        fatalError("Missing support for VIS \(vis)")
    }
    return result
}

private func check(_ frame: SSTVFrame, x: Int, y: Int, rgb: [Int]) {
    precondition(y < frame.rows, "Only received \(frame.rows) rows for VIS \(frame.mode.vis)")
    let start = (y * frame.mode.width + x) * 4
    let actual = frame.rgba[start..<(start + 3)].map(Int.init)
    precondition(zip(actual, rgb).allSatisfy { abs($0 - $1) < 25 },
                 "VIS \(frame.mode.vis) at (\(x), \(y)) expected \(rgb), got \(actual)")
}

private var invalid = Signal(rate: 48_000)
invalid.header(8, badParity: true)
invalid.tone(1200, 9)
invalid.tone(1500, 3)
invalid.tone(1900, 350)
precondition(invalid.decode() == nil, "Accepted a corrupt VIS header")

private var robot = Signal(rate: 48_000, offset: 22)
robot.header(8)
for y in 0..<240 { robot.robot36(line: y) }
robot.tone(1900, 50)
guard let full = robot.decode() else { fatalError("Missed Robot 36") }
precondition(full.mode.vis == 8 && full.mode.width == 320 && full.mode.height == 240 && full.rows == 240)
precondition(full.complete && !full.partial)
for y in [0, 1, 238, 239] {
    check(full, x: 148, y: y, rgb: [255, 0, 0])
    check(full, x: 172, y: y, rgb: [0, 0, 255])
}
print("PASS VIS parity rejection and full Robot 36 at 48 kHz with noise and tuning offset")

private var pd = Signal(rate: 44_100)
pd.header(95)
for pair in 0..<3 {
    // Some transmitters combine the first sync with the end of VIS.
    pd.pdPair(scan: 121.6, sync: pair != 0)
}
pd.tone(1900, 50)
guard let pair = pd.decode() else { fatalError("Missed PD120") }
precondition(pair.mode.vis == 95 && pair.mode.width == 640 && pair.mode.height == 496 && pair.rows == 6)
check(pair, x: 300, y: 0, rgb: [255, 0, 0])
check(pair, x: 300, y: 2, rgb: [255, 0, 0])
check(pair, x: 340, y: 2, rgb: [0, 0, 255])
check(pair, x: 300, y: 3, rgb: [179, 0, 0])
print("PASS PD120 combined VIS/sync, progressive luminance and shared chrominance at 44.1 kHz")

let changed = SSTVDecoder()
changed.feed(pd.samples, sampleRate: pd.rate)
changed.feed(robot.samples, sampleRate: robot.rate)
precondition(changed.problem != nil && changed.frame?.rows == 6)
print("PASS a sample-rate change stops decoding and preserves the current picture")

for scottie in [false, true] {
    let vis = scottie ? 60 : 44
    let scan = scottie ? 138.240 : 146.432
    var rgb = Signal(rate: 44_100)
    rgb.header(vis)
    if scottie { rgb.tone(1200, 9) }
    for y in 0..<4 {
        // An alternating red component exposes a one-line slip at Scottie's mid-line sync.
        let red = y.isMultiple(of: 2) ? 64.0 : 192.0
        rgb.rgb(scottie: scottie, scan: scan, red: red)
    }
    rgb.tone(1900, 50)
    guard let frame = rgb.decode() else { fatalError("Missed VIS \(vis)") }
    precondition(frame.mode.vis == vis && frame.mode.width == 320 && frame.mode.height == 256)
    check(frame, x: 148, y: 1, rgb: [192, 255, 0])
    check(frame, x: 148, y: 2, rgb: [64, 255, 0])
    check(frame, x: 172, y: 2, rgb: [255, 0, 128])
}
print("PASS Martin M1 and Scottie S1 sync placement and RGB channel order")

// Listen partway into a scan. In Robot 36 the first audible sync introduces
// the Cb line, so treating it as the first line of a pair swaps the colors.
private let scans: [(vis: Int, ms: Double)] = [
    (8, 88), (12, 138), (44, 146.432), (40, 73.216),
    (60, 138.240), (56, 88.064), (76, 345.6),
    (93, 91.52), (99, 170.24), (95, 121.6), (98, 195.584),
    (96, 183.04), (97, 244.48), (94, 228.8)
]
precondition(Set(scans.map(\.vis)) == Set(SSTVMode.supported.map(\.vis)))
for (vis, scan) in scans {
    let martin = vis == 44 || vis == 40
    let scottie = vis == 60 || vis == 56 || vis == 76
    var signal = Signal(rate: vis.isMultiple(of: 2) ? 48_000 : 44_100, offset: -19)
    for i in 0..<7 {
        switch vis {
        case 8:
            signal.robot36(line: 2 * i)
            signal.robot36(line: 2 * i + 1)
        case 12: signal.robot72()
        case 44, 40, 60, 56, 76: signal.rgb(scottie: scottie, scan: scan, red: 64)
        default: signal.pdPair(scan: scan)
        }
    }
    signal.tone(1900, 30)
    for selection in [nil, mode(vis)] {
        guard let frame = signal.decode(manualMode: selection, skipping: 2_501) else {
            fatalError("No mid-picture lock on VIS \(vis) with \(selection?.name ?? "Auto")")
        }
        precondition(frame.mode.vis == vis && frame.partial && !frame.complete && frame.rows > 0)
        let left = frame.mode.width / 4, right = 3 * left
        let row = frame.rows - (vis >= 93 ? 2 : 1)
        check(frame, x: left, y: row, rgb: martin || scottie ? [64, 255, 0] : [255, 0, 0])
        check(frame, x: right, y: row, rgb: martin || scottie ? [255, 0, 128] : [0, 0, 255])
    }
    if vis == 8 || vis == 12 {
        let other = mode(vis == 8 ? 12 : 8)
        precondition(signal.decode(manualMode: other) == nil, "Mistook VIS \(vis) for \(other.name)")
    }
}
print("PASS automatic and manual mid-picture lock, mode identity and color alignment in all 14 modes")

private var noise = Signal(rate: 48_000)
noise.tone(0, 3_000) // At zero phase only the seeded noise remains.
noise.tone(1200, 1_000)
noise.tone(1900, 1_000)
for selection in [nil, mode(8)] {
    precondition(noise.decode(manualMode: selection) == nil, "False lock on noise or steady tones")
}
precondition(pd.decode(manualMode: mode(44)) == nil, "Manual mode overridden by a different VIS header")
// Seven Robot 36 sync intervals span 1050 ms, just 0.3 ms short of Scottie DX.
precondition(robot.decode(manualMode: mode(76), skipping: 65_000) == nil, "Robot 36 mistaken for Scottie DX")
print("PASS noise, sustained tones, wrong Robot mode, Scottie DX alias and conflicting VIS cannot force a lock")

private var resumed = Signal(rate: pd.rate)
for _ in 0..<6 { resumed.pdPair(scan: 121.6) }
resumed.tone(1900, 15)
let damaged = SSTVDecoder()
private var badVIS = Signal(rate: pd.rate)
badVIS.header(95, badParity: true)
badVIS.feed(damaged)
resumed.feed(damaged)
precondition(damaged.frame?.mode.vis == 95 && damaged.frame?.partial == true)
print("PASS damaged VIS falls back to line timing")

// A valid VIS is still in the search buffer when the very first sync is
// lost. It must not be mistaken for the start of a second transmission.
private var firstFade = Signal(rate: pd.rate)
firstFade.header(95)
let firstPulse = firstFade.samples.count
for _ in 0..<6 { firstFade.pdPair(scan: 121.6) }
firstFade.tone(1900, 15)
let pulseSamples = Int(firstFade.rate * 0.020)
firstFade.samples.replaceSubrange(firstPulse..<(firstPulse + pulseSamples), with: repeatElement(0, count: pulseSamples))
let early = SSTVDecoder()
firstFade.feed(early)
guard let lateStart = early.frame else { fatalError("Lost clean VIS after an early fade") }
precondition(lateStart.mode.vis == 95 && lateStart.partial && lateStart.rows >= 2)
precondition(!early.recovering && !early.finished && early.problem == nil)
check(lateStart, x: 300, y: lateStart.rows - 2, rgb: [255, 0, 0])
print("PASS a clean VIS followed by a lost first sync resumes on later scans")

for packetGap in [false, true] {
    let decoder = SSTVDecoder(manualMode: packetGap ? mode(95) : nil)
    pd.feed(decoder)
    precondition(decoder.frame?.rows == 6 && decoder.frame?.partial == false)
    if packetGap {
        decoder.discontinuity()
    } else {
        decoder.feed(Array(repeating: 0, count: 88_200), sampleRate: pd.rate)
    }
    precondition(decoder.problem == nil && decoder.recovering)
    let previousRows = decoder.frame?.rows ?? 0
    precondition(previousRows >= 6)
    resumed.feed(decoder, skipping: 513)
    guard let recovered = decoder.frame else { fatalError("Lost picture during recovery") }
    precondition(decoder.problem == nil && !decoder.recovering && recovered.rows > previousRows)
    precondition(recovered.mode.vis == 95 && recovered.partial && !recovered.complete)
    check(recovered, x: 300, y: 0, rgb: [255, 0, 0])
    check(recovered, x: 340, y: recovered.rows - 2, rgb: [0, 0, 255])
    if !packetGap {
        precondition(recovered.rgba[6 * recovered.mode.width * 4 + 3] == 0, "Fade replaced with invented pixels")
    }
    let silentSecond = [Float](repeating: 0, count: Int(pd.rate))
    for _ in 0..<18 { decoder.feed(silentSecond, sampleRate: pd.rate) }
    precondition(decoder.finished && decoder.frame?.partial == true && decoder.frame?.complete == false)
    precondition((decoder.frame?.rows ?? 0) >= recovered.rows)
}
print("PASS fade and packet loss recovery preserves old and new rows, then finishes partial on long silence")

let boundary = SSTVDecoder()
pd.feed(boundary)
boundary.discontinuity()
pd.feed(boundary)
precondition(boundary.finished && boundary.frame?.partial == true)
precondition(boundary.frame?.rows == pair.rows && boundary.frame?.rgba == pair.rgba)
print("PASS a new VIS header during recovery ends the partial picture even in the same mode")
