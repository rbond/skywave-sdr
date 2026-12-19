import AppKit
import SwiftUI
@testable import SkywaveSDR

// Exercise the actual spectrum and waterfall drawing with a minute of synthesized
// USB audio. Only the in-memory FFT receives samples, never the audio device.
@MainActor private func digitalPlot(endingAt end: Date) throws -> FTActivityGraphModel {
    guard let input = FTAudioSpectrum() else { throw RadioError.message("FFT unavailable") }
    let graph = FTActivityGraphModel()
    graph.input = input
    var seed = UInt32(17)
    let tones: [[Double]] = [[620, 1530, 2220], [930, 1820], [620, 1280, 2220], [930, 1530, 2620]]
    for row in 0..<300 {
        var frame = [Float](repeating: 0, count: 19_200)
        for index in 0..<2_400 {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            var sample = (Double(seed) / Double(UInt32.max) - 0.5) * 0.008
            let phase = 2 * Double.pi * Double(index) / 12_000
            for tone in tones[row / 75] {
                sample += 0.004 * sin(phase * (tone + Double(row % 6) * 6.25))
            }
            // The USB receiver path samples one left channel value every 4 frames.
            frame[index * 8] = Float(sample)
        }
        input.append(frame, endingAt: end.addingTimeInterval(Double(row - 299) * 0.2))
    }
    graph.update(smoothing: .raw)
    return graph
}

@MainActor func checkDigital(_ session: RadioSession, root: URL, prefs: UserDefaults) async throws {
    let grid = "EM73"
    prefs.set(grid, forKey: "WSPRReceiverGrid")
    prefs.set(DigitalReceiverSource.sdr.rawValue, forKey: "FTReceiverSource")
    prefs.set(DigitalReceiverSource.sdr.rawValue, forKey: "WSPRReceiverSource")
    prefs.set(false, forKey: "FTMonitorAudio")
    let spots = WSPRSpot.parse("""
        261218 1722 -11 0.1 14.097130 K1QA FN42 27
        261218 1720 -21 0.2 14.097150 W6ST CM87 30
        261218 1718 -17 0.1 14.097090 VE3SQ FN03 23
        261218 1716 -12 0.3 14.097180 K7QA CN87 20
        261218 1714 -19 0.1 14.097050 W5SQ EM12 33
        """, source: .imported)
    guard spots.count == 5 else { throw RadioError.message("Missing WSPR fixtures") }
    let end = spots[0].time
    let graph = try digitalPlot(endingAt: end)
    let decodes = spots.enumerated().map { index, spot in
        FTDecode(time: end.addingTimeInterval(-15 * Double(index + 1)), mode: .ft8, frequency: 14_074_000,
                 snr: spot.snr, audioOffset: [1530, 620, 1820, 2220, 1280][index], timingOffset: spot.timingOffset,
                 message: "CQ \(spot.callsign) \(spot.locator ?? "")",
                 details: .init(kind: .cq, station: spot.callsign, locator: spot.locator))
    }
    try await render(FTActivityView(session: session, initialDecodes: decodes, graph: graph),
                     "digital", width: 1060, height: 840, compare: true, rootWindow: true)
    guard graph.history.count == FTAudioSpectrumFrame.historyDepth, graph.trace.bins.count == FTAudioSpectrumFrame.width else {
        throw RadioError.message("Switching cleared the digital spectrum or its history")
    }
    try await render(FTActivityView(session: session), "digital-small", width: 830, height: 690, rootWindow: true)
    try await render(FTActivityGraphPlot(graph: graph, range: .automatic, selected: decodes[0], period: 15,
                                         listening: true).padding(),
                     "digital-graph", width: 840, height: 320, compare: true)
    try await render(FTDecodeDetailsView(decode: decodes[0], receiverGrid: grid, onClose: {}).padding(10),
                     "digital-decode", width: 345, height: 360, compare: true)

    let history = root.appendingPathComponent("wspr-spots.json")
    let data = try JSONEncoder().encode(spots)
    try data.write(to: history)
    try await render(WSPRView(session: session, historyURL: { history }), "wspr",
                     width: 1050, height: 780, compare: true, rootWindow: true)
    guard try Data(contentsOf: history) == data, prefs.string(forKey: "WSPRReceiverGrid") == grid else {
        throw RadioError.message("WSPR history or receiver grid changed while switching")
    }
    try await render(WSPRView(session: session, historyURL: { root.appendingPathComponent("empty.json") }),
                     "wspr-small", width: 880, height: 575, rootWindow: true)
    try await render(WSPRAntennaGuide(expanded: .constant(true)).padding(12),
                     "wspr-guide", width: 650, height: 230, compare: true)
    try await render(RTTYView(session: session), "rtty", width: 820, height: 610, compare: true, rootWindow: true)
    try await render(RTTYView(session: session), "rtty-small", width: 745, height: 420, rootWindow: true)
}
