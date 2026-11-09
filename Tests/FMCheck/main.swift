import Foundation
func require(_ condition: Bool, _ message: String) { if !condition { fatalError(message) } }
let count = 1_024_000
var signal = [UInt8](); signal.reserveCapacity(count*2)
var phase = 0.0
for n in 0..<count {
    phase += 2 * .pi * 40_000 * sin(2 * .pi * 1000 * Double(n) / 2_048_000) / 2_048_000
    signal.append(UInt8(max(0,min(255,127.5 + 100*cos(phase)))))
    signal.append(UInt8(max(0,min(255,127.5 + 100*sin(phase)))))
}
var whole = FMDemodulator()
let expected = whole.process(signal, count: signal.count)
var chunked = FMDemodulator(), result: [Float] = []
for offset in stride(from: 0, to: signal.count, by: 131072) {
    let chunk = Array(signal[offset..<min(offset+131072,signal.count)])
    result += chunked.process(chunk,count:chunk.count)
}
require(result == expected, "Block boundaries alter decoded audio")
require(result.count == 48000, "Wrong output sample count")
let mono = stride(from: 0, to: result.count, by: 2).map { result[$0] }
require(stride(from: 0, to: result.count, by: 2).allSatisfy { result[$0] == result[$0+1] }, "Mono channels differ")
let trimmed = Array(mono.dropFirst(2400))
let rms = sqrt(trimmed.reduce(0.0) { $0 + Double($1*$1) } / Double(trimmed.count))
let crossings = zip(trimmed,trimmed.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
let frequency = Double(crossings) * 48000 / Double(trimmed.count)
require(abs(frequency-1000) < 5, "Incorrect decoded pitch: \(frequency)")
require(rms > 0.2 && rms < 0.5, "Unexpected level: \(rms)")
require(result.allSatisfy { $0.isFinite }, "Invalid samples")
var silence = FMDemodulator()
require(silence.process([UInt8](repeating:128,count:131072),count:131072).allSatisfy { $0.isFinite }, "Silence produced invalid samples")
print("PASS: 48 kHz output, 1 kHz FM tone (\(frequency) Hz), RMS \(rms), exact block continuity, finite silence")
