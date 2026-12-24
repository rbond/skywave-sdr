import Foundation

/// Library-wide planning information. The goal includes both sides of a
/// train/test split, but never uses a prediction as a reference label.
struct TrainingReadiness: Sendable {
    typealias Item = TrainingDataset.Item
    static let target = 100
    static let families = Array(SignalClassifier.families.dropLast())
    static var goal: Int { target * families.count }

    static func family(for item: Item) -> String? {
        guard item.eligible, let hz = item.waterfall?.effectiveBinHz,
              let label = SignalModelEvaluation.canonicalLabel(item.label),
              SignalClassifier.supports(label, binHz: hz) else { return nil }
        return label
    }

    static func exclusion(for item: Item) -> String? {
        guard item.sample.verdict == .accepted else { return nil }
        if let problem = item.problem ?? item.exclusion { return problem }
        guard let image = item.waterfall else { return "Missing waterfall" }
        if item.label.isEmpty { return "Missing classification" }
        guard let label = SignalModelEvaluation.canonicalLabel(item.label) else {
            return "This label falls outside the model’s supported families. Keep it if it is accurate."
        }
        return resolutionWarning(for: label, binHz: image.effectiveBinHz)
    }

    static func resolutionWarning(for label: String, binHz: Double) -> String? {
        guard !SignalClassifier.supports(label, binHz: binHz) else { return nil }
        let name = label == "Other" ? "a control" : label
        return "You can keep this label. At \(SignalReference.hz(binHz)) per column, the model can’t use this waterfall for \(name)."
    }

    struct Count: Sendable {
        var saved = 0
        var usable = 0
    }

    enum Dimension: String, CaseIterable, Sendable {
        case receiver = "Receiver", antenna = "Antenna", band = "Frequency", margin = "Above noise", time = "Local time"

        func value(_ item: Item) -> String {
            let entry = item.sample.entry
            switch self {
            case .receiver:
                return Self.name(entry.receiver)
            case .antenna:
                let profile = entry.setup?.antenna ?? ""
                return Self.name(profile.isEmpty || profile == "Default antenna" ? entry.antenna : profile)
            case .band:
                let mhz = entry.frequency / 1e6
                let breaks = [0, 3, 5, 7, 10, 14, 18, 30, 88, 108, 144, 174, 300, 420, 470, 900, 1_000]
                guard let i = breaks.lastIndex(where: { Double($0) <= mhz }), mhz > 0 else { return "Unspecified" }
                return i + 1 < breaks.count ? "\(breaks[i])–\(breaks[i + 1]) MHz" : "1 GHz and above"
            case .margin:
                guard let db = entry.measurements.margin, db.isFinite else { return "Unmeasured" }
                return db < 6 ? "Below 6 dB" : db < 12 ? "6 to <12 dB" : db < 20 ? "12 to <20 dB" : "20 dB and above"
            case .time:
                return ["00–06", "06–12", "12–18", "18–24"][Calendar.current.component(.hour, from: entry.date) / 6]
            }
        }

        private static func name(_ input: String) -> String {
            let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "Unspecified" : text
        }
    }

    struct Suggestion: Identifiable, Sendable {
        let id: String
        let range: String
        let action: String
        let missing: Int
    }

    /// Search windows based on Skywave's patrol and listening presets. They
    /// prioritize collection, never identify a transmission or change a dial.
    private struct Window {
        let family: String
        let low, high: Double
        let action: String
        let dial: Bool
        init(_ family: String, _ low: Double, _ high: Double, _ action: String) {
            self.family = family
            self.low = low
            self.high = high
            self.action = action
            dial = false
        }
        init(_ family: String, preset: FTFrequencyPreset, mode: FTDigitalMode) {
            self.family = family
            low = Double(preset.frequency) / 1e6
            // A decoded transmission is above the USB dial. Include the
            // passband in coverage, but display only the actual dial preset.
            high = low + 0.0032
            action = "\(mode.rawValue) · USB dial"
            dial = true
        }
        func contains(_ hz: Double) -> Bool { (low * 1e6...high * 1e6).contains(hz) }
        var range: String {
            if dial { return String(format: "%.4f", low) }
            func mhz(_ value: Double) -> String { String(format: "%.3f", value) }
            return mhz(low) + "–" + mhz(high)
        }
    }

    private static func digitalWindows(_ mode: FTDigitalMode, family: String? = nil) -> [Window] {
        mode.presets.filter { ["20 m", "40 m"].contains($0.band) }
            .map { Window(family ?? mode.rawValue, preset: $0, mode: mode) }
    }

    private static let windows = [
        Window("AM", 5.90, 6.20, "Shortwave broadcasts"),
        Window("AM", 9.30, 9.99, "Shortwave broadcasts"),
        Window("NFM", 162.40, 162.55, "Weather channels"),
        Window("NFM", 462.55, 462.725, "Personal radio"),
        Window("WFM", 88.1, 89.1, "Broadcast FM"),
        Window("WFM", 99.1, 100.1, "Broadcast FM"),
        Window("SSB", 14.20, 14.35, "20 m voice"),
        Window("SSB", 7.18, 7.30, "40 m voice"),
        Window("FSK", 14.08, 14.10, "Check for RTTY"),
        Window("FSK", 7.07, 7.10, "Check for RTTY"),
        Window("Carrier", 4.75, 5.10, "Check steady tones"),
        Window("Carrier", 7.20, 7.60, "Check steady tones")
    ] + digitalWindows(.ft4) + digitalWindows(.ft8) + digitalWindows(.wspr) + digitalWindows(.jt9, family: "MFSK")

    private(set) var counts = [String: Int]()
    private(set) var diversity = [Dimension: [String: Count]]()
    private(set) var suggestions = [Suggestion]()
    private(set) var priorities = [Item]()
    private(set) var reasons = [UUID: String]()
    private(set) var confirmed = 0
    private(set) var decoderConfirmed = 0
    private(set) var pending = 0
    private(set) var lowContrast = 0
    private(set) var savedFrequencies = 0
    private(set) var usableFrequencies = 0
    var targets: Int { counts.values.reduce(0, +) - controls }
    var controls: Int { counts["Other", default: 0] }
    var credited: Int { Self.families.reduce(0) { $0 + min(Self.target, counts[$1, default: 0]) } }
    var excluded: Int { confirmed - targets - controls }

    init(items: [Item] = []) {
        var all = Set<UInt32>(), seen = Set<UInt32>(), seenImages = Set<[UInt8]>()
        var seenGroups = Set<TrainingDataset.Group>()
        var coverage = [Int](repeating: 0, count: Self.windows.count)
        for item in items {
            if item.sample.verdict == .accepted { confirmed += 1 }
            if item.sample.isDecoderConfirmed { decoderConfirmed += 1 }
            if item.sample.verdict == .pending {
                pending += 1
                if item.problem == TrainingWaterfall.Issue.lowContrast.rawValue { lowContrast += 1 }
            }
            all.insert(item.group.frequency)
            let family = Self.family(for: item)
            if let family, let image = item.waterfall {
                counts[family, default: 0] += 1
                seenImages.insert(image.pixels)
                seen.insert(item.group.frequency)
                for (index, window) in Self.windows.enumerated()
                where window.family == family && window.contains(item.sample.entry.frequency) {
                    coverage[index] += 1
                }
            }
            if item.confirmed && item.waterfall != nil { seenGroups.insert(item.group) }
            for axis in Dimension.allCases {
                let value = axis.value(item)
                diversity[axis, default: [:]][value, default: Count()].saved += 1
                if family != nil { diversity[axis, default: [:]][value, default: Count()].usable += 1 }
            }
        }
        savedFrequencies = all.count
        usableFrequencies = seen.count
        var suggestedWindows = [Window]()
        for family in Self.families {
            let missing = Self.target - counts[family, default: 0]
            guard missing > 0, let best = Self.windows.indices.filter({ Self.windows[$0].family == family })
                .min(by: { coverage[$0] < coverage[$1] }) else { continue }
            let window = Self.windows[best]
            suggestedWindows.append(window)
            suggestions.append(Suggestion(id: family, range: window.range, action: window.action, missing: missing))
        }
        suggestions.sort { $0.missing > $1.missing }

        // Rank unique, reviewable traces using only coverage and measurement
        // metadata. In particular, do not peek at the classifier or proposals.
        typealias Candidate = (item: Item, score: Int, reason: String)
        var ranked = [Candidate]()
        for item in items where item.sample.verdict == .pending {
            guard let image = item.waterfall, SignalClassifier.binRange.contains(image.effectiveBinHz),
                  !seenGroups.contains(item.group), !seenImages.contains(image.pixels) else { continue }
            let newChannel = !seen.contains(item.group.frequency)
            var score = newChannel ? 100 : 0
            var reason = newChannel ? "New frequency group" : "Different session"
            let inGap = suggestedWindows.contains {
                $0.contains(item.sample.entry.frequency) &&
                    SignalClassifier.supports($0.family, binHz: image.effectiveBinHz)
            }
            if inGap { score += 60; reason = "In a suggested search range" }
            for axis in Dimension.allCases {
                let bucket = axis.value(item)
                guard bucket != "Unspecified", bucket != "Unmeasured" else { continue }
                let n = diversity[axis]?[bucket]?.usable ?? 0
                score += 30 / (1 + n)
            }
            ranked.append((item, score, reason))
        }
        ranked.sort { $0.score != $1.score ? $0.score > $1.score : Item.preferred($0.item, $1.item) }
        // Start with one from each band before showing the next round. This
        // also works in a new library where no families have been confirmed.
        var buckets = [String: Int]()
        var rounds = [[Candidate]]()
        for candidate in ranked {
            let item = candidate.item
            guard let image = item.waterfall, !seenGroups.contains(item.group), !seenImages.contains(image.pixels) else { continue }
            seenImages.insert(image.pixels)
            seenGroups.insert(item.group)
            let key = Dimension.band.value(item)
            let round = buckets[key, default: 0]
            buckets[key] = round + 1
            if rounds.count == round { rounds.append([]) }
            rounds[round].append(candidate)
        }
        for candidate in rounds.joined() {
            priorities.append(candidate.item)
            reasons[candidate.item.id] = candidate.reason
        }
    }
}

extension TrainingStore {
    func readiness(_ items: [TrainingDataset.Item]) -> TrainingReadiness {
        TrainingReadiness(items: items)
    }
}
