// Offline receive-path check using a generated WSPR type-1 packet.
// From the project root:
// swiftc -O -module-cache-path .build/module-cache SkywaveSDR/WSPRDecoder.swift Tools/WSPR/main.swift -o .build/wspr-check
// .build/wspr-check .build/tools/wsjt-x/wsprd-arm64/wsprd

import Foundation

final class RecordingBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: WSPRRecording?
    func store(_ recording: WSPRRecording) { lock.withLock { value = recording } }
    func read() -> WSPRRecording? { lock.withLock { value } }
}

let zero = Date(timeIntervalSince1970: 1_800_000_000)
let box = RecordingBox()
let capture = WSPRCapture { box.store($0) }
let chunk = Array(repeating: Float(0.25), count: 48_000 * 2)
for second in 119...234 {
    capture.append(chunk, endingAt: zero.addingTimeInterval(Double(second)))
}
guard let recording = box.read() else { fatalError("No recording from a full UTC slot") }
precondition(recording.start == zero.addingTimeInterval(120))
precondition(recording.samples.count == 114 * 12_000)
precondition(recording.samples.allSatisfy { $0 == 8_192 })
let wave = recording.waveData()
precondition(wave.count == 44 + 114 * 24_000)
precondition(String(decoding: wave.prefix(4), as: UTF8.self) == "RIFF")
precondition(WSPRGrid("FN42")?.latitude == 42.5 && WSPRGrid("FN42")?.longitude == -71)
precondition(WSPRGrid("FN42mm") != nil && WSPRGrid("FN42zz") == nil)
let log = """
 261108 2240 -19 0.25 14.097130 K1ABC FN42 37 0
 261108 2242 -24 0.00 14.097158 PJ4/K1ABC 37 1
 261108 2244 -26 0.00 14.097158 <...> FK52UD 37 1
 261108 2246 -26 0.00 14.097158 K1ABC FN42 xx 1
 """
let parsed = WSPRSpot.parse(log, source: .imported)
precondition(parsed.count == 3 && parsed[0].locator == "FN42" && parsed[1].locator == nil && parsed[2].locator == "FK52UD")
precondition(parsed[0].time == WSPRSpot.utcFormatter("yyyyMMdd HHmm").date(from: "20261108 2240"))
print("WSPR UTC capture, WAV header, grid conversion and WSJT-X log parsing passed.")

guard CommandLine.arguments.count == 2 else { exit(0) }
let helper = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL

// WSPR type 1 message K1ABC FN42 37, using the published 50-bit layout.
var call: UInt64 = 36
call = call * 36 + 20
call = call * 10 + 1
for code: UInt64 in [0, 1, 2] { call = call * 27 + code }
let grid: UInt64 = (179 - 10 * 5 - 4) * 180 + 10 * 13 + 2
let message = (call << 22) | (grid * 128 + 37 + 64)
var register: UInt32 = 0
var bits: [Int] = []
for index in 0..<81 {
    let bit = index < 50 ? UInt32((message >> (49 - index)) & 1) : 0
    register = (register << 1) | bit
    bits.append((register & 0xf2d05351).nonzeroBitCount % 2)
    bits.append((register & 0xe4613c47).nonzeroBitCount % 2)
}

let syncText = """
 11000000100011100010
 01011110000000010010
 00000010110011010001
 10100001101010101001
 00101100011000011010
 00100000100100111011
 01101100011000000101
 00110000000110101100
 00
 """
let sync = syncText.compactMap(\.wholeNumberValue)
precondition(sync.count == 162)
var symbols = sync
var source = 0
for i in 0..<256 {
    let reversed = (0..<8).reduce(0) { partial, j in (partial << 1) | ((i >> j) & 1) }
    if reversed < 162 {
        symbols[reversed] += 2 * bits[source]
        source += 1
    }
}
let samplesPerSymbol = 8192
var samples = [Int16](repeating: 0, count: WSPRRecording.sampleCount)
var phase = 0.0
for (index, tone) in symbols.enumerated() {
    let frequency = 1500.0 + Double(tone) * 12_000 / Double(samplesPerSymbol)
    let step = 2 * Double.pi * frequency / 12_000
    for i in 0..<samplesPerSymbol {
        samples[12_000 + index * samplesPerSymbol + i] = Int16(4_000 * sin(phase))
        phase += step
    }
}

let testDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("Skywave-WSPR-Test-\(UUID())")
try FileManager.default.createDirectory(at: testDirectory, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: testDirectory) }
let file = testDirectory.appendingPathComponent("270115_0800.wav")
try WSPRRecording(start: zero, samples: samples).waveData().write(to: file)
let readBack = try WSPRRecording.readWave(file)
precondition(readBack.samples == samples)
let liveBox = RecordingBox()
let liveCapture = WSPRCapture { liveBox.store($0) }
liveCapture.append(chunk, endingAt: zero)
for second in 0..<WSPRRecording.captureSeconds {
    var stereo = [Float]()
    stereo.reserveCapacity(48_000 * 2)
    let first = second * WSPRRecording.sampleRate
    for sample in samples[first..<first + WSPRRecording.sampleRate] {
        stereo.append(contentsOf: repeatElement(Float(sample) / 32_767, count: 8))
    }
    liveCapture.append(stereo, endingAt: zero.addingTimeInterval(Double(second + 1)))
}
guard let liveRecording = liveBox.read() else { fatalError("Generated WSPR capture did not complete") }
precondition(liveRecording.samples == readBack.samples)
let decoder = try WSPRDecoder(executable: helper)
let done = DispatchSemaphore(value: 0)
decoder.submit(liveRecording, frequency: WSPRBand.meters20.rawValue, source: .live) { result in
    do {
        let decoded = try result.get()
        precondition(decoded.contains { $0.callsign == "K1ABC" && $0.locator == "FN42" && $0.power == 37 },
                     "Generated WSPR beacon was not decoded: \(decoded)")
        print("WSJT-X decoded generated WSPR radio audio as K1ABC FN42 37 dBm.")
    } catch {
        fatalError(error.localizedDescription)
    }
    done.signal()
}
precondition(done.wait(timeout: .now() + 70) == .success)
let silent = WSPRRecording(start: zero, samples: Array(repeating: 0, count: WSPRRecording.sampleCount))
decoder.submit(silent, frequency: WSPRBand.meters20.rawValue, source: .live) { result in
    do {
        let spots = try result.get()
        precondition(spots.isEmpty, "Quiet WSPR slot returned spots")
        print("Quiet WSPR recording returned zero spots.")
    } catch {
        fatalError(error.localizedDescription)
    }
    done.signal()
}
precondition(done.wait(timeout: .now() + 70) == .success)
