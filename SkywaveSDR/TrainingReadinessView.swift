import SwiftUI

struct TrainingReadinessView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let summary: TrainingReadiness
    let review: (TrainingFilter) -> Void
    @State private var dimension = TrainingReadiness.Dimension.receiver
    private let target = TrainingReadiness.target
    private let goal = TrainingReadiness.goal

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header.studioToolPanel(studio, padding: 12)
                HStack(alignment: .top, spacing: 18) {
                    families.frame(width: 306)
                    Divider()
                    suggestions.frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(14)
                .background(.quaternary.opacity(studio ? 0 : 0.45), in: RoundedRectangle(cornerRadius: 10))
                .studioToolPanel(studio, padding: 0)
                VStack(alignment: .leading, spacing: 5) {
                    Label("Decoder confirmations", systemImage: "checkmark.seal").font(.headline)
                    Text("Before starting, turn on **Save decoder-confirmed training samples** in Digital Modes Activity Map for FT4, FT8, WSPR or JT9 (MFSK), or in Amateur RTTY for two-tone FSK. Background Monitoring band plans can collect FT4, FT8 and WSPR.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.studioToolPanel(studio, padding: 12)
                controls.studioToolPanel(studio, padding: 12)
                if !studio { Divider() }
                diversity.studioToolPanel(studio, padding: 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 10).padding(.bottom, 12)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Label("CNN readiness", systemImage: "chart.bar").font(.title3.bold())
                Text("\(summary.credited) / \(goal)").font(.title2.bold()).monospacedDigit()
                    .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                ProgressView(value: Double(summary.credited), total: Double(goal))
                    .tint(studio ? StudioDeskColors.accent : .mint).accessibilityLabel("Balanced coverage")
                Button("Review priorities (\(summary.priorities.count))", systemImage: "checklist") { review(.priority) }
                    .buttonStyle(.borderedProminent).disabled(summary.priorities.isEmpty)
            }
            Text("Up to \(target) usable signals per family count toward this goal for a future CNN. Train & compare uses boosted trees.")
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Text(summary.targets == 1 ? "1 usable signal" : "\(summary.targets) usable signals").bold()
                Text(summary.controls == 1 ? "1 control" : "\(summary.controls) controls")
                Text("\(summary.pending) unreviewed")
                if summary.decoderConfirmed > 0 {
                    Button("\(summary.decoderConfirmed) decoder confirmed") { review(.decoderConfirmed) }
                        .buttonStyle(.link)
                        .help("Includes decoder confirmations that are excluded from training.")
                }
                if summary.excluded > 0 {
                    Button(summary.excluded == 1 ? "1 excluded confirmation" : "\(summary.excluded) excluded confirmations") { review(.excluded) }
                        .buttonStyle(.link)
                }
            }.monospacedDigit()
        }
    }

    private var families: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Signal families").font(.headline)
            ForEach(TrainingReadiness.families, id: \.self) { family in
                let count = summary.counts[family, default: 0]
                HStack(spacing: 6) {
                    Text(family).frame(width: 56, alignment: .leading)
                    ProgressView(value: Double(min(count, target)), total: Double(target))
                        .tint(count >= target ? Color.mint : Color.accentColor)
                        .accessibilityLabel(family)
                    Text("\(count) / \(target)").monospacedDigit().frame(width: 88, alignment: .trailing)
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.mint)
                        .opacity(count >= target ? 1 : 0).accessibilityHidden(true)
                }
            }
        }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Collection suggestions · MHz").font(.headline)
            if summary.suggestions.isEmpty {
                Label("All family targets reached", systemImage: "checkmark.circle.fill").foregroundStyle(.mint)
                Text("Try a different antenna, signal strength or time of day. Keep a separate night for testing.")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    ForEach(summary.suggestions) { row in
                        GridRow {
                            Text(row.id)
                            Text(row.range).monospacedDigit().textSelection(.enabled)
                                .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                            Text(row.action).foregroundStyle(.secondary)
                        }.help("\(row.missing) more \(row.id) examples to reach the goal")
                    }
                }
                Text("Use these as starting points. A frequency alone can’t confirm the mode.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Noise / interference").font(.headline)
                Spacer()
                Button("View controls (\(summary.controls))") { review(.controls) }.disabled(summary.controls == 0)
                Button("Low contrast (\(summary.lowContrast))") { review(.lowContrast) }.disabled(summary.lowContrast == 0)
            }
            Text("Confirm only noise or interference you recognize. Leave uncertain signals unreviewed. Controls test whether the model answers Unknown.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var diversity: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Dataset diversity").font(.headline)
                Spacer()
                Text("\(summary.usableFrequencies) of \(summary.savedFrequencies) frequency groups represented")
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            Picker("Compare", selection: $dimension) {
                ForEach(TrainingReadiness.Dimension.allCases, id: \.self) { axis in Text(axis.rawValue).tag(axis) }
            }.pickerStyle(.segmented).labelsHidden()
            let buckets = summary.diversity[dimension] ?? [:]
            if buckets.isEmpty {
                Text("Enable Collect while detecting in Samples to build a picture of your reception.").foregroundStyle(.secondary)
            } else {
                HStack {
                    Text(dimension.rawValue)
                    Spacer()
                    Text("Saved").frame(width: 90, alignment: .trailing)
                    Text("Usable").frame(width: 90, alignment: .trailing)
                }.font(.callout).foregroundStyle(.secondary)
                ForEach(buckets.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, id: \.self) { key in
                    if let count = buckets[key] {
                        HStack {
                            Text(key).lineLimit(1).help(key)
                            Spacer()
                            Text(count.saved.formatted()).frame(width: 90, alignment: .trailing)
                            Text(count.usable.formatted()).frame(width: 90, alignment: .trailing)
                        }.monospacedDigit()
                    }
                }
                Text("Usable includes confirmed signals and controls at supported resolutions. Receiver and antenna names reflect the setup saved with each capture.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
