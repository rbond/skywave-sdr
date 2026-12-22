import SwiftUI

struct PatrolReportView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let run: OvernightSession
    let notebook: DiscoveryNotebook
    let training: TrainingStore
    let select: (OvernightSignal) -> Void
    var body: some View {
        if run.completion != nil, run.patrol != nil || !run.signals.isEmpty {
            ReceptionReviewButton(run: run, notebook: notebook, training: training)
        }
        if let bands = run.patrol {
            DisclosureGroup("Band patrol · \(bands.count) ranges · \(OvernightSession.duration(run.waitingSeconds ?? 0)) outside schedule") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(bands) { band in Text(band.label).font(.caption.monospacedDigit()) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        if let highlights = run.highlights, !highlights.isEmpty {
            if studio { StudioSectionHeader(title: "Morning highlights", symbol: "sunrise") }
            else { Text("Morning highlights").font(.headline) }
            ForEach(highlights) { item in
                Button(item.label) { if let signal = run.signals[item.frequency] { select(signal) } }.buttonStyle(.link)
            }
            Text("Compared with available history on this receiver and setup. Only frequencies with at least five seconds of activity qualify.")
                .foregroundStyle(.secondary).font(.caption)
        }
    }
}
