import Combine
import SwiftUI

struct FTGraphReceiverReadout: Equatable {
    var frequency: UInt32? = nil
    var overload: Bool? = nil
}

/// Polling is confined to the graph subtree. The results and main controls aren't
/// subscribers to graph state and don't rebuild when another audio frame arrives.
struct FTActivityGraphToolbar: View {
    @ObservedObject var graph: FTActivityGraphModel
    @Binding var expanded: Bool
    @Binding var range: SpectrumLevelRange
    @Binding var smoothing: SpectrumSmoothing
    let overloadLabel: String
    let receiverReadout: () -> FTGraphReceiverReadout
    @State private var receiver = FTGraphReceiverReadout()
    // A new publisher on each parent refresh can be cancelled/restarted before
    // its first tick when another receiver also reports telemetry every 200 ms.
    @State private var timer = Timer.publish(every: 0.2, on: .main, in: .common).autoconnect()

    var body: some View {
        SpectrumToolbar(title: "Wide Graph", expanded: $expanded, spectrumRange: $range, spectrumSmoothing: $smoothing) {
            SpectrumReadouts(frequencyLabel: receiver.frequency.map { String(format: "%.4f MHz USB", Double($0) / 1_000_000) },
                             noiseFloor: graph.trace.noiseFloor,
                             rfOverload: receiver.frequency == nil ? nil : receiver.overload,
                             cpuCores: graph.cpuCores, overloadLabel: overloadLabel)
        }
        .onReceive(timer) { _ in
            graph.update(smoothing: smoothing)
            let next = receiverReadout()
            if receiver != next { receiver = next }
        }
        .onChange(of: smoothing) { _, value in graph.resmooth(value) }
    }
}

struct FTActivityGraphPlot: View {
    @ObservedObject var graph: FTActivityGraphModel
    let range: SpectrumLevelRange
    let selected: FTDecode?
    let period: Double
    let listening: Bool

    var body: some View {
        FTWideGraph(trace: graph.trace,
                    levels: range.limits(noiseFloor: graph.trace.noiseFloor, peak: graph.trace.bins.max()),
                    history: graph.history, selected: selected, period: period, listening: listening)
    }
}
