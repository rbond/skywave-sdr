import SwiftUI

struct MonitorCoverageView: View {
    let run: BackgroundMonitorRun
    let coverage: MonitorCoverage
    var compact = false
    @State private var focused: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !coverage.highlights.isEmpty {
                Label("Morning highlights", systemImage: "sunrise").font(.callout.weight(.semibold))
                ForEach(coverage.highlights, id: \.self) { text in
                    Text(text).font(.callout.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !coverage.buckets.isEmpty {
                if compact {
                    DisclosureGroup("Coverage and noise floor") { detail }
                } else {
                    detail
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("5-minute intervals").fontWeight(.medium)
                Spacer()
                if run.reportElapsed > 0 {
                    Text(String(format: "%.1f%% covered", min(100, 100 * run.covered / run.reportElapsed)))
                }
                Text(OvernightSession.duration(run.reportElapsed - run.covered) + " missing")
            }
            chart
            HStack {
                Text(run.start, style: .time)
                Spacer()
                Text("● Noise floor").foregroundStyle(.cyan)
                Text(run.isBandDiscovery ? "● Checks with signal" : "● Active").foregroundStyle(.mint)
                Text("● Covered").foregroundStyle(.secondary)
                Text("● Missing").foregroundStyle(.orange)
                Spacer()
                Text(run.through, style: .time)
            }.font(.caption)
            let bucket = focused.flatMap { coverage.buckets.indices.contains($0) ? coverage.buckets[$0] : nil } ?? coverage.buckets.last
            if let bucket {
                Text(readout(bucket)).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            }
            if let quiet = coverage.buckets.min(by: { ($0.noise ?? .infinity) < ($1.noise ?? .infinity) }),
               let level = quiet.noise, coverage.buckets.count > 1 {
                Text("Lowest average floor " + String(format: "%.1f dBFS", level) + " at " +
                     quiet.start.formatted(date: .omitted, time: .shortened))
                    .foregroundStyle(.secondary)
            }
            if !coverage.bands.isEmpty {
                DisclosureGroup("Band patrol · \(coverage.bands.count) " + (coverage.bands.count == 1 ? "range" : "ranges")) {
                    rangeStats
                }
            }
            if !coverage.gaps.isEmpty {
                DisclosureGroup("Interruptions · Latest \(coverage.gaps.count) of \(run.gaps)") {
                    ForEach(coverage.gaps.reversed()) { gap in
                        HStack {
                            Text(gap.start.formatted(date: .omitted, time: .standard)).monospacedDigit()
                            Text(gap.reason).lineLimit(2).help(gap.reason)
                            Spacer()
                            Text(OvernightSession.duration(gap.end.timeIntervalSince(gap.start))).monospacedDigit()
                        }
                    }
                }.foregroundStyle(.orange)
            }
        }
        .font(.callout)
        .padding(.top, compact ? 8 : 0)
    }

    private var rangeStats: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
            GridRow {
                Text("Range")
                Text("Visits")
                Text("Covered")
                Text("With signal / Checks")
            }.fontWeight(.medium).foregroundStyle(.secondary)
            ForEach(coverage.bands) { band in
                if run.ranges.indices.contains(band.id) {
                    let range = run.ranges[band.id]
                    GridRow {
                        Text(SignalReference.hz(Double(range.lower)) + " – " + SignalReference.hz(Double(range.upper)))
                        Text(band.visits.formatted()).gridColumnAlignment(.trailing)
                        Text(OvernightSession.duration(band.covered)).gridColumnAlignment(.trailing)
                        Text("\(band.detected) / \(band.checks)").gridColumnAlignment(.trailing)
                    }
                }
            }
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .help("A visit counts once across consecutive slices of the same range. Covered time uses only fresh measurements.")
    }

    private func readout(_ bucket: MonitorCoverage.Bucket) -> String {
        let start = bucket.start.formatted(date: .omitted, time: .standard)
        let floor = bucket.noise.map { String(format: "%.1f dBFS", $0) } ?? "No noise reading"
        let signal = run.isBandDiscovery ? "\(bucket.detected) of \(bucket.checks) checks with signal" :
            OvernightSession.duration(bucket.active) + " active"
        return [start, floor, signal, OvernightSession.duration(bucket.missing(through: run.through)) + " missing"]
            .joined(separator: " · ")
    }

    // The green strip is independent of time coverage. A hit in a spectrum
    // check is never treated as one second of continuous reception.
    private var chart: some View {
        let buckets = coverage.buckets
        let floors = buckets.compactMap(\.noise)
        let low = (floors.min() ?? -100) - 1
        let high = (floors.max() ?? -80) + 1
        return GeometryReader { proxy in
            let width = proxy.size.width / Double(max(1, buckets.count))
            Canvas { context, size in
                let height = size.height - 29
                var previous: CGPoint?
                for (i, bucket) in buckets.enumerated() {
                    let x = Double(i) * width
                    let time = max(0.001, bucket.elapsed(through: run.through))
                    let missing = min(1, bucket.missing(through: run.through) / time)
                    let activity = min(1, bucket.activity(band: run.isBandDiscovery))
                    let segment = CGRect(x: x, y: height + 17, width: width, height: 10)
                    context.fill(Path(segment), with: .color(.secondary.opacity(0.35)))
                    context.fill(Path(CGRect(x: x, y: segment.maxY - 10 * missing, width: width, height: 10 * missing)),
                                 with: .color(.orange))
                    context.fill(Path(CGRect(x: x, y: height + 14 - 10 * activity, width: width, height: 10 * activity)),
                                 with: .color(.mint))
                    if i == focused {
                        context.fill(Path(CGRect(x: x, y: 0, width: width, height: size.height)),
                                     with: .color(.primary.opacity(0.12)))
                    }
                    guard let value = bucket.noise else { previous = nil; continue }
                    let point = CGPoint(x: x + width / 2, y: height * (high - value) / (high - low))
                    if let previous {
                        var line = Path()
                        line.move(to: previous)
                        line.addLine(to: point)
                        context.stroke(line, with: .color(.cyan), lineWidth: 1.5)
                    }
                    context.fill(Path(ellipseIn: CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4)),
                                 with: .color(.cyan))
                    previous = point
                }
            }
            .onContinuousHover { phase in
                if case .active(let location) = phase, width > 0 {
                    focused = min(buckets.count - 1, max(0, Int(location.x / width)))
                } else { focused = nil }
            }
        }
        .frame(height: 86)
        .accessibilityLabel("Five-minute noise floor, signal activity and receiver coverage")
        .help("Move over an interval for its values. Missing time includes tuning and settling between visits.")
    }
}

struct MonitorTrainingButton: View {
    let run: BackgroundMonitorRun
    @EnvironmentObject private var training: DiscoveryTrainingPresentation

    var body: some View {
        if let count = run.trainingCount, count > 0 {
            Button(count == 1 ? "1 training sample" : "\(count) training samples", systemImage: "waveform.badge.plus") {
                training.request = .init(run: run.id)
            }
            .controlSize(.small)
            .help("Review this session’s samples. The count reflects original saves.")
        }
    }
}
