import Foundation

/// A line exactly at zero IF is ambiguous at one tuning. Record the test
/// independently of any real station found at the old RF frequency.
struct MonitorDCShift: Codable, Sendable {
    let original: UInt32
    let shifted: UInt32
    var followed = false
}

/// Per tuning, on the unpooled FFT only. A constant I/Q bias gives a stationary
/// peak in bin N/2 and a Hann lobe in the two adjacent bins. Peak grouping can
/// move the apparent midpoint by several kHz, so test *before* grouping.
struct MonitorDCSpike {
    private struct Observation {
        let date: Date
        let excess: Float
        let prominence: Float
        let skirt: Float
    }
    private var recent = [Observation]()

    /// Returns the replacement floor only while the line remains isolated.
    /// Never edit the radio snapshot, displayed spectrum or saved RF data.
    mutating func replacement(in bins: [Float], at date: Date, threshold: Float) -> Float? {
        guard bins.count == 8192 else {
            recent.removeAll(keepingCapacity: true)
            return nil
        }
        if let last = recent.last, !(0...0.35).contains(date.timeIntervalSince(last.date)) {
            recent.removeAll(keepingCapacity: true)
        }
        let mid = bins.count / 2
        let reference = (9...32).flatMap { [bins[mid - $0], bins[mid + $0]] }.sorted()
        let floor = reference[reference.count / 2]
        let flanks = (2...8).flatMap { [bins[mid - $0], bins[mid + $0]] }.sorted()
        let skirt = flanks[flanks.count - 4] - floor
        let prominence = bins[mid] - max(bins[mid - 1], bins[mid + 1])
        let level = bins[mid] - floor
        recent.append(.init(date: date, excess: level, prominence: prominence, skirt: skirt))
        recent.removeAll { date.timeIntervalSince($0.date) > 1 }
        guard recent.count >= 6, date.timeIntervalSince(recent[0].date) >= 0.5 else { return nil }

        // A majority of fresh frames must agree. Use local contrast, not
        // absolute power. Don't notch a modulated station as it opens up.
        let middle = recent.count / 2
        let strength = recent.map(\.excess).sorted()
        guard level >= 2, strength[middle] >= 5, strength[strength.count - 1] >= threshold - 1,
              recent.map(\.prominence).sorted()[middle] >= 1.5,
              recent.map(\.skirt).sorted()[middle] < 6,
              skirt < 9, prominence >= -5 else { return nil }
        return floor
    }
}

extension BackgroundBandSlice {
    /// On an automatic silent hold, move DC just outside the analysis window.
    /// Stay on the original FFT grid, with both band edges inside the guarded
    /// receiver passband. Never change a requested dial or rotate extra slices.
    @MainActor func shiftedForDC(plan: ActivityMonitorPlan, targets: Int, session: RadioSession,
                                 device: RadioDevice, antenna: ReceiverAntenna) -> Self? {
        guard targets == 1, plan.detectsDCSpikes, plan.listenAlong != true,
              plan.captures?.audioEnabled != true,
              patrol?.listen?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false else { return nil }
        let mode = station.mode
        let half = Int(Self.usableWidth(for: mode, on: device) / 2)
        let center = Int(station.frequency + mode.tunerOffset)
        let step = Int(mode.radioRate / 8192)
        let low = Int(range.lower), high = Int(range.upper)
        guard step > 0, (low...high).contains(center) else { return nil }
        let below = center - ((center - low + 20_000 + step - 1) / step) * step
        let above = center + ((high - center + 20_000 + step - 1) / step) * step
        for next in [below, above] {
            guard next - half <= low, next + half >= high,
                  let dial = UInt32(exactly: next - Int(mode.tunerOffset)),
                  session.receptionIssue(dial, mode: mode, receiver: device, antenna: antenna) == nil else { continue }
            let shifted = PinnedStation(frequency: dial, mode: mode, name: station.name)
            return Self(station: shifted, range: range, requested: requested,
                        patrol: patrol, dwell: dwell, hunting: hunting)
        }
        return nil
    }
}
