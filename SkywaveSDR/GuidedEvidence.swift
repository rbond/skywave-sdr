import Foundation

/// A temporary, read-only explanation for one selection. No link to the
/// review form or the store and no prediction attached to TrainingSample.
struct GuidedEvidence: Sendable {
    typealias Item = TrainingDataset.Item

    struct Clue: Identifiable, Sendable {
        let title, detail: String
        var id: String { title }
        var hasBroadcastListing = false
    }

    let family: String?
    let score: Double?
    let model: String
    let clues: [Clue]

    var caution: String? {
        guard family == "NFM" || family == "WFM", clues.contains(where: \.hasBroadcastListing) else { return nil }
        return "FM is unusual for a scheduled shortwave broadcast. Compare AM too. Skip if you can’t verify the signal."
    }

    // Rank available evidence, never a model's guess or a draft label. Prefer
    // a clip with enough audible content for an audio fingerprint, then any
    // playable clip. A missing fingerprint alone doesn't establish silence.
    private static func hasDetail(_ item: Item) -> Bool {
        guard let detail = item.sample.detail, (2...513).contains(detail.levels.count),
              detail.lowerHz.isFinite, detail.binHz.isFinite, detail.binHz > 0 else { return false }
        return detail.levels.allSatisfy(\.isFinite)
    }

    private static func savedStation(_ item: Item) -> String? {
        let prefix = "HFCC · "
        guard let hint = item.sample.entry.suggestions.first(where: { $0.hasPrefix(prefix) }) else { return nil }
        let name = hint.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    static func reason(_ item: Item) -> String {
        var reasons = [String]()
        if item.audio { reasons.append("Audio") }
        if hasDetail(item) { reasons.append("Fine spectrum") }
        if savedStation(item) != nil { reasons.append("HFCC hint") }
        if item.resolved { reasons.append("Measured width") }
        return reasons.isEmpty ? "Waterfall" : reasons.prefix(2).joined(separator: " · ")
    }

    // Hash each normalized image as one buffer. Array equality still checks
    // every byte on a hit, without a second copy of up to 10,000 crops.
    private struct Pixels: Hashable {
        let bytes: [UInt8]
        func hash(into hasher: inout Hasher) {
            bytes.withUnsafeBytes { hasher.combine(bytes: $0) }
        }
    }

    static func queue(_ items: [Item]) -> [Item] {
        var groups = Set<TrainingDataset.Group>(), images = Set<Pixels>()
        var ranked = [(index: Int, group: TrainingDataset.Group, rank: Int)]()
        ranked.reserveCapacity(items.count)
        for (index, item) in items.enumerated() {
            guard let image = item.waterfall else { continue }
            if item.confirmed {
                groups.insert(item.group)
                images.insert(Pixels(bytes: image.pixels))
                continue
            }
            guard item.sample.verdict == .pending else { continue }
            var rank = item.audio ? (item.sample.spectrum == nil ? 8 : 16) : 0
            if hasDetail(item) { rank += 4 }
            if savedStation(item) != nil { rank += 2 }
            if SignalClassifier.binRange.contains(image.effectiveBinHz), image.effectiveBinHz <= 1_000 { rank += 1 }
            ranked.append((index, item.group, rank))
        }
        ranked.sort { a, b in
            a.rank != b.rank ? a.rank > b.rank : Item.preferred(items[a.index], items[b.index])
        }
        return ranked.compactMap { candidate in
            let item = items[candidate.index]
            guard !groups.contains(candidate.group), let pixels = item.waterfall?.pixels,
                  images.insert(Pixels(bytes: pixels)).inserted else { return nil }
            groups.insert(candidate.group)
            return item
        }
    }

    static func analyze(_ item: Item, schedule: ShortwaveSchedule? = nil, bundle: Bundle = .main) async -> Self {
        await runner.analyze(item, schedule: schedule, bundle: bundle)
    }

    private static let runner = Runner()

    /// Load the bundled classifier on demand and keep it off the UI and SDR
    /// queues. Frequencies, station names and listening modes never enter it.
    private actor Runner {
        private var cached: (url: URL, classifier: SignalClassifier)?

        func analyze(_ item: Item, schedule: ShortwaveSchedule?, bundle: Bundle) -> GuidedEvidence {
            let shape = item.waterfall.map(SignalShape.init)
            let clues = GuidedEvidence.describe(item, shape: shape, schedule: schedule)
            func unavailable(_ message: String) -> GuidedEvidence {
                GuidedEvidence(family: nil, score: nil, model: message, clues: clues)
            }
            guard let shape else { return unavailable("No model score · waterfall unavailable or unsuitable.") }
            guard SignalClassifier.binRange.contains(shape.binHz) else {
                return unavailable("No model score · waterfall resolution outside the model’s range.")
            }
            guard !Task.isCancelled else { return unavailable("Check cancelled.") }
            do {
                let classifier: SignalClassifier
                if let cached, cached.url == bundle.bundleURL {
                    classifier = cached.classifier
                } else {
                    classifier = try SignalClassifier(bundle: bundle)
                    cached = (bundle.bundleURL, classifier)
                }
                let scores = try classifier.scores(shape)
                let family = SignalClassifier.decision(scores, binHz: shape.binHz)
                guard family != "Unknown", let score = scores[family] else {
                    if shape.binHz > 1_000 {
                        return unavailable("Unknown · only WFM can be suggested at this resolution.")
                    }
                    if let top = scores.max(by: { $0.value < $1.value }),
                       !SignalClassifier.supports(top.key, binHz: shape.binHz) {
                        return unavailable("Unknown · the leading family needs a different waterfall resolution.")
                    }
                    if let other = scores["Other"], other >= SignalClassifier.minimumScore {
                        return unavailable("Unknown · no supported family stood out. This does not prove noise.")
                    }
                    return unavailable("Unknown · the model score or lead was too low.")
                }
                let percent = score.formatted(.percent.precision(.fractionLength(0)))
                return GuidedEvidence(family: family, score: score,
                    model: "Possible \(family) · \(percent) model score (uncalibrated)", clues: clues)
            } catch {
                return unavailable("Model unavailable · " + error.localizedDescription)
            }
        }
    }

    private static func describe(_ item: Item, shape: SignalShape?, schedule: ShortwaveSchedule?) -> [Clue] {
        let entry = item.sample.entry
        var clues = [Clue]()
        if let shape {
            clues.append(Clue(title: "Waterfall", detail: pattern(shape)))
        } else {
            clues.append(Clue(title: "Waterfall", detail: item.problem ?? "No usable waterfall."))
        }
        let m = entry.measurements
        var width = "Unresolved. A narrow line can hide modulation."
        if m.clipped {
            width = "The trace reaches the capture edge. Its full width is unknown."
        } else if let hz = m.width, hz.isFinite, hz > 0 {
            width = SignalReference.hz(hz) + " measured"
            if let bin = shape?.binHz, bin > 0 {
                let columns = hz / bin
                width += columns < 3 ? " · too few columns for detail" :
                    " · about \(columns.formatted(.number.precision(.fractionLength(0)))) saved columns"
            }
        }
        clues.append(Clue(title: "Width", detail: width))
        if let band = band(entry.frequency) { clues.append(Clue(title: "Band", detail: band)) }
        if (2e6...30e6).contains(entry.frequency) {
            clues.append(station(item, schedule: schedule))
        }
        return clues
    }

    // Describe measured features independent of any guessed family. Require
    // energy outside the main lobe before mentioning two sides of a peak.
    private static func pattern(_ shape: SignalShape) -> String {
        let f = shape.features
        if f["peakPair", default: 0] < -0.06 {
            return "Two peaks brighten in turn. Check for other pitches before deciding this is two-tone FSK."
        }
        if f["peakPersistence", default: 0] >= 0.75, f["contrast", default: 0] >= 0.35,
           f["peakGap", default: 0] >= 0.18 {
            let centered = f["peakOffset", default: 32] + f["centerShift", default: 32] <= 4
            if centered, f["pairedEnergy", default: 0] >= 0.35, f["wingImbalance", default: 1] < 0.18,
               f["peakAsymmetry", default: 1] < 0.15 {
                return "A steady central line has similar energy on both sides."
            }
            if f["wingImbalance", default: 0] >= 0.35 {
                return "A steady line has more energy on one side. Check for a nearby signal."
            }
            return centered ? "A steady line near the middle could be a carrier." :
                "A steady peak stands out. Check whether it belongs to this signal."
        }
        if f["widthMean", default: 0] >= 10 {
            return "A broad strip fills much of the view. Compare its width and edges."
        }
        if f["drift", default: 0] >= 2 {
            return "The brightest area shifts in frequency. Look for repeated changes."
        }
        return "No single line clearly stands out across the capture."
    }

    private static func band(_ hz: Double) -> String? {
        switch hz {
        case 5.90e6...6.20e6: "49 m shortwave broadcast range · 5.9–6.2 MHz"
        case 7.18e6...7.30e6: "40 m amateur voice search range · other signals can overlap"
        case 14.20e6...14.35e6: "20 m amateur voice search range"
        case 3e6..<30e6: "HF · shortwave includes many modulation types"
        case 88e6...108e6: "FM broadcast range · 88–108 MHz"
        case 118e6..<137e6: "VHF aviation voice range"
        case 162.4e6...162.55e6: "Near U.S. weather radio channels"
        case 462.55e6...462.725e6: "Near U.S. personal radio channels"
        case 30e6..<300e6: "VHF · 30–300 MHz"
        case 300e6..<3e9: "UHF · 300 MHz–3 GHz"
        default: nil
        }
    }

    private static func station(_ item: Item, schedule: ShortwaveSchedule?) -> Clue {
        func clue(_ text: String, listed: Bool = false) -> Clue {
            Clue(title: "Schedule", detail: text, hasBroadcastListing: listed)
        }
        if let saved = savedStation(item) { return clue("HFCC hint at capture · " + saved, listed: true) }
        guard let time = item.sample.entry.observation.scheduleTime else { return clue("Recording time unknown.") }
        guard let schedule else { return clue("No local HFCC schedule. Update it in Shortwave Guide.") }
        guard schedule.season == ShortwaveSchedule.season(at: time) else {
            return clue("The saved HFCC schedule covers a different season.")
        }
        let listings = schedule.matches(hz: item.sample.entry.frequency, time: time)
        guard let first = listings.first else { return clue("No HFCC listing within 1 kHz at capture time.") }
        let name = first.broadcaster.isEmpty ? "Unnamed station" : first.broadcaster
        let more = listings.count > 1 ? " · +\(listings.count - 1) more" : ""
        return clue("HFCC lists \(name) at \(SignalReference.hz(Double(first.frequency))) · \(first.timeLabel)" + more, listed: true)
    }
}
