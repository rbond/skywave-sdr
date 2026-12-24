import SwiftUI

/// The Help experiment replays recorded predictions. Neither changing the
/// slider nor opening Help runs a model or requests samples from a receiver.
struct ClassifierExamples: Decodable, Sendable {
    enum Source: String, CaseIterable, CodingKey, Sendable {
        case sweep, am = "AM", nfm = "NFM", wfm = "WFM", ssb = "SSB", fsk = "FSK", carrier = "Carrier"
        case ft4 = "FT4", ft8 = "FT8", wspr = "WSPR", mfsk = "MFSK", other = "Other"

        var label: String {
            switch self {
            case .sweep: "AM · adjustable depth"
            case .am: "AM · amplitude modulation"
            case .nfm: "NFM · narrow FM"
            case .wfm: "WFM · wide FM"
            case .ssb: "SSB · single sideband"
            case .fsk: "FSK · two tones / RTTY"
            case .carrier: "Carrier · unmodulated"
            case .ft4: "FT4 · 4-GFSK"
            case .ft8: "FT8 · 8-GFSK"
            case .wspr: "WSPR · 4-FSK"
            case .mfsk: "MFSK · other multitone"
            case .other: "Other · control"
            }
        }
    }

    struct Example: Decodable, Sendable {
        let pixels: Data
        let span: Int
        let first, second, result: String
        let top, next: Double
        var lead: Double { top - next }
    }

    let sweep: [Example]
    let families: [Source: Example]

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: Source.self)
        sweep = try data.decode([Example].self, forKey: .sweep)
        var fixed = [Source: Example]()
        for key in Source.allCases where key != .sweep {
            fixed[key] = try data.decode(Example.self, forKey: key)
        }
        families = fixed
        guard sweep.count == 51, (sweep + Array(fixed.values)).allSatisfy({
            $0.pixels.count == TrainingWaterfall.rows * TrainingWaterfall.columns &&
                $0.next >= 0 && $0.top >= $0.next && $0.top <= 1 && $0.span > 0
        }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Invalid classifier demonstration data."))
        }
    }

    static let bundled: Self? = {
        guard let url = Bundle.main.url(forResource: "ClassifierExamples", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }()
}

struct ClassifierExperiment: View {
    @Environment(\.studioMapDetail) private var studio
    typealias Example = ClassifierExamples.Example
    @State private var source = ClassifierExamples.Source.sweep
    @State private var depth = 48.0

    var body: some View {
        if let examples = ClassifierExamples.bundled {
            let sample = examples.families[source] ?? examples.sweep[Int(depth / 2)]
            VStack(alignment: .leading, spacing: 10) {
                Picker("Simulated signal", selection: $source) {
                    ForEach(ClassifierExamples.Source.allCases, id: \.self) { option in
                        Text(option.label).tag(option)
                    }
                }.pickerStyle(.menu)
                if source == .sweep {
                    HStack {
                        Text("AM depth")
                        Slider(value: $depth, in: 0...100, step: 2)
                            .accessibilityLabel("AM modulation depth")
                            .accessibilityValue("\(Int(depth)) percent")
                        Text("\(Int(depth))%").monospacedDigit().frame(width: 40, alignment: .trailing)
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 18) {
                        waterfall(sample, height: 138).frame(minWidth: 202)
                        results(sample).frame(minWidth: 245)
                    }
                    VStack(spacing: 10) {
                        waterfall(sample, height: 90)
                        results(sample)
                    }
                }
                Text(explanation(sample)).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .background {
                let shape = RoundedRectangle(cornerRadius: 10)
                if studio { shape.fill(StudioDeskColors.workArea) }
                else { shape.fill(.quaternary.opacity(0.5)) }
            }
        } else {
            Text("The recorded examples are unavailable.")
                .foregroundStyle(.secondary)
        }
    }

    private func waterfall(_ sample: Example, height: CGFloat) -> some View {
        VStack(spacing: 5) {
            WaterfallView(trainingPixels: sample.pixels).frame(height: height)
                .accessibilityLabel("Simulated \(source.label) waterfall. Newest row at the top.")
            HStack {
                Text("Frequency →")
                Spacer()
                Text("\(sample.span) Hz span").monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private func results(_ sample: Example) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Core ML scores · Top two of \(SignalClassifier.families.count)").font(.callout.bold())
            score(sample.first, sample.top)
            score(sample.second, sample.next)
            Divider()
            check("Top score", sample.top, SignalClassifier.minimumScore)
            check("Lead", sample.lead, SignalClassifier.minimumLead)
            HStack {
                Text("Skywave result")
                Spacer()
                Text(sample.result).bold()
            }.font(.headline)
        }.monospacedDigit()
    }

    private func score(_ family: String, _ value: Double) -> some View {
        HStack {
            Text(family).frame(width: 50, alignment: .leading)
            ProgressView(value: value).progressViewStyle(.linear).accessibilityHidden(true)
            Text(String(format: "%.3f", value))
        }.accessibilityElement(children: .combine)
    }

    private func check(_ name: String, _ value: Double, _ threshold: Double) -> some View {
        let passed = value >= threshold
        return HStack {
            Text(String(format: "%@ ≥ %.2f", name, threshold))
            Spacer()
            Text(String(format: "%.3f", value))
            Label(passed ? "Pass" : "Low", systemImage: passed ? "checkmark.circle" : "minus.circle")
                .foregroundStyle(passed ? Color.primary : Color.orange)
        }.font(.callout).accessibilityElement(children: .combine)
    }

    private func explanation(_ sample: Example) -> String {
        if sample.first == "Other" { return "Other had the highest score. Skywave returns Unknown for a possible noise or interference control." }
        if sample.top < SignalClassifier.minimumScore { return "The leading score falls below the acceptance threshold." }
        if sample.lead < SignalClassifier.minimumLead { return "The top score passes, but the two choices are too close together." }
        if sample.result == "Unknown" { return "The waterfall resolution doesn’t support the leading family." }
        if source == .sweep && depth > 0 && sample.result == "Carrier" {
            return "The simulator added AM, but the model still sees a bare carrier."
        }
        if source != .sweep && sample.result != source.rawValue {
            return "The classifier missed this simulated example. A model score is only a hint."
        }
        if [.ft4, .ft8, .wspr, .mfsk].contains(source) {
            return "The model recognized this simulated signal from its narrow waterfall. Only a matching decode can supply a decoder confirmation."
        }
        return "The predicted family matches this simulated signal."
    }
}
