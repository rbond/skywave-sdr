import Foundation

/// The trainer and Core ML client see the same crop. Absolute RF frequency,
/// gain, site, decoder, schedule hints and human decisions are not features.
struct SignalShape {
    let features: [String: Double]
    let binHz: Double

    init(_ image: TrainingWaterfall) {
        binHz = image.effectiveBinHz
        let n = TrainingWaterfall.columns
        let dx = image.effectiveBinHz * Double(image.originalColumns) / Double(n)
        let rows = stride(from: 0, to: image.pixels.count, by: n).map { start in
            image.pixels[start..<start+n].map { Double($0) / 255 }
        }
        func mean(_ a: [Double]) -> Double { a.reduce(0, +) / Double(a.count) }
        func deviation(_ a: [Double]) -> Double {
            let center = mean(a)
            return sqrt(mean(a.map { ($0 - center) * ($0 - center) }))
        }
        func weightedCenter(_ a: [Double]) -> Double {
            let total = a.reduce(0, +)
            guard total > 0 else { return Double(n - 1) / 2 }
            return a.enumerated().reduce(0.0) { $0 + Double($1.offset) * $1.element } / total
        }
        // Emphasize persistent peaks and distinguish a fixed carrier with
        // sidebands from a mobile peak or alternating tones.
        let weights = rows.map { $0.map { pow(max(0, $0 - 0.28), 2) } }
        let profile = (0..<n).map { i in mean(rows.map { $0[i] }) }
        let average = (0..<n).map { i in mean(weights.map { $0[i] }) }
        let peak = profile.indices.max(by: { profile[$0] < profile[$1] })!
        let strongest = profile[peak]
        let center = weightedCenter(average)
        let spread = sqrt(average.enumerated().reduce(0.0) {
            $0 + $1.element * pow(Double($1.offset) - center, 2)
        } / max(0.0001, average.reduce(0,+)))
        let widths = rows.map { row in Double(row.filter { $0 >= 0.5 }.count) }
        let peaks = rows.map { $0.max()! }
        let peakSeries = rows.map { $0[peak] }
        let movement = weights.map(weightedCenter)
        let change = zip(rows, rows.dropFirst()).map { a, b in
            mean(zip(a, b).map { abs($0 - $1) })
        }
        let symmetry = (0..<(n / 2)).map { i in abs(profile[i] - profile[n - 1 - i]) }
        let radial = (1...(n / 2)).map { i in
            abs((peak >= i ? profile[peak-i] : 0) - (peak+i < n ? profile[peak+i] : 0))
        }
        let sidePeaks = profile.indices.filter { abs($0 - peak) > 3 }
        let runnerUp = sidePeaks.max(by: { profile[$0] < profile[$1] })!
        let transitions = zip(movement, movement.dropFirst()).map { abs($0 - $1) }
        let peakCorrelation = mean(rows.map { ($0[peak] - strongest) * ($0[runnerUp] - profile[runnerUp]) })
        let edgeCount = n / 8
        let edge = mean(Array(profile.prefix(edgeCount)) + Array(profile.suffix(edgeCount)))
        // Compare simultaneous sidebands around the strongest bin of each
        // row, following drift. Skip the Hann main lobe on both sides.
        let skip = max(2, Int(ceil(2.5 * Double(n) / Double(image.originalColumns))))
        var paired = [Double](), single = [Double](), imbalance = [Double]()
        for row in rows {
            let i = row.indices.max { row[$0] < row[$1] }!
            let left = row.prefix(max(0, i - skip + 1)).max() ?? 0
            let right = row.dropFirst(i + skip).max() ?? 0
            paired.append(min(left, right))
            single.append(max(left, right))
            imbalance.append(abs(left - right))
        }
        features = [
            "pairedEnergy": mean(paired), "pairedMotion": deviation(paired),
            "outerEnergy": mean(single), "wingImbalance": mean(imbalance),
            "occupiedHz": log2(1 + mean(widths) * dx), "spreadHz": log2(1 + spread * dx),
            "widthMean": mean(widths), "widthVariation": deviation(widths),
            "profileSpread": spread, "profileVariation": deviation(profile),
            "peakLevel": strongest, "peakStability": deviation(peakSeries),
            "peakPersistence": mean(peakSeries.map { $0 > 0.65 ? 1 : 0 }),
            "peakGap": strongest - profile[runnerUp], "peakPair": peakCorrelation,
            "peakSpacing": log2(1 + Double(abs(peak - runnerUp)) * dx),
            "peakOffset": abs(Double(peak) - center), "centerShift": abs(center - Double(n - 1) / 2),
            "power": mean(profile), "edgeLevel": edge, "contrast": strongest - edge,
            "asymmetry": mean(symmetry), "peakAsymmetry": mean(radial),
            "drift": deviation(movement), "motion": mean(transitions),
            "motionVariation": deviation(transitions), "timeVariation": mean(change),
            "peakVariation": deviation(peaks), "maxMean": mean(peaks)
        ]
    }
}
