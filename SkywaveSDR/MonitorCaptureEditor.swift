import SwiftUI

/// Apply edits to a draft only. The plan itself still needs to be saved.
struct MonitorCaptureEditor: View {
    let plan: ActivityMonitorPlan
    let accept: (ActivityMonitorPlan) -> Void
    @State private var options: MonitorCaptureSettings
    @State private var recordAudio: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.receiverDeskLayout) private var layout

    init(plan: ActivityMonitorPlan, accept: @escaping (ActivityMonitorPlan) -> Void) {
        self.plan = plan
        self.accept = accept
        _options = State(initialValue: plan.captures ?? MonitorCaptureSettings())
        _recordAudio = State(initialValue: plan.recordAudio)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Automatic Captures", systemImage: "waveform.badge.plus").font(.title2.bold())
                Spacer()
                SkywaveHelpButton(.autoCaptures)
            }
            Text(plan.name.isEmpty ? plan.receiverName : plan.name + " · " + plan.receiverName)
                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Signal Journal · Waterfalls").font(.headline)
                    Toggle("Unidentified signals", isOn: $options.unknown)
                    Toggle("Strong signals", isOn: $options.strong)
                    Toggle("Watched frequencies", isOn: $options.watched)
                    Text("After 5 seconds of activity, save once per channel every 30 minutes. Strong signals require at least 12 dB above noise. Review in Signal Discovery → Saved → Journal.")
                        .font(.callout).foregroundStyle(.secondary)
                    Divider()
                    if plan.isBandDiscovery {
                        Text("Signal Journal · On-dial audio").font(.headline)
                        Toggle("Record watched signals", isOn: $options.watchedAudio)
                        Toggle("Sample strong signals", isOn: $options.strongAudio)
                        Text("Attach up to 10 seconds of audio to a trace at the receiver dial. Set a fixed dial on a range to target a frequency.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text("Transmission Inbox").font(.headline)
                        Toggle("Record audio on active channels", isOn: $recordAudio)
                        Text("The Inbox manages its own clips and storage limits.").font(.callout).foregroundStyle(.secondary)
                    }
                    Divider()
                    Text("Classifier training").font(.headline)
                    Toggle("Collect training samples", isOn: $options.training)
                    if options.training {
                        VStack(alignment: .leading, spacing: 8) {
                            if plan.isBandDiscovery {
                                Toggle("Save decoder-confirmed digital samples", isOn: Binding(
                                    get: { options.trainingDigital == true }, set: { options.trainingDigital = $0 ? true : nil }))
                                if options.trainingDigital == true {
                                    let dials = DigitalMonitorChannel.dials(in: plan.ranges)
                                    if dials.isEmpty {
                                        Label("No standard FT8, FT4 or WSPR dial in these ranges.", systemImage: "exclamationmark.triangle")
                                            .font(.callout).foregroundStyle(.orange)
                                    } else {
                                        Text(dials.joined(separator: "\n")).font(.callout.monospacedDigit())
                                        Text("Allow 1 minute per tuning for FT8 or FT4 and 4 minutes for WSPR. Each confirmed signal saves a separate waterfall without audio or I/Q.")
                                            .font(.callout).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            Toggle("Include tuned audio", isOn: $options.trainingAudio)
                            Toggle("Include off-dial audio previews", isOn: $options.trainingPreview)
                            Toggle("Include fine spectrum detail", isOn: $options.trainingDetail)
                            Toggle("Include raw I/Q samples", isOn: $options.trainingIQ)
                            Text("Optional media requires a compatible live stream. Review samples in Signal Discovery → Saved → Training samples.")
                                .font(.callout).foregroundStyle(.secondary)
                        }.padding(.leading, 22)
                    }
                    Divider()
                    Text("Storage").font(.headline)
                    number(plan.isBandDiscovery ? "Waterfall-only saves per session" : "Waterfalls per session", $options.limit, in: 0...500)
                    if plan.isBandDiscovery { number("Audio clips per session", $options.clipLimit, in: 0...500) }
                    number("Keep free on disk (GB)", $options.reserveGB, in: 1...100)
                    Toggle("Expire unedited Journal captures", isOn: Binding(
                        get: { options.retentionDays > 0 }, set: { options.retentionDays = $0 ? 90 : 0 }))
                    if options.retentionDays > 0 {
                        number("Keep for (days)", $options.retentionDays, in: 1...3650)
                    }
                    Text("Limits apply to new captures. A zero limit disables that save. Journal entries are kept until you delete them unless you choose expiry here. Training and Activity History use separate storage settings.")
                        .font(.callout).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 10)
                    .fixedSize(horizontal: false, vertical: true)
            }.scrollIndicators(.visible, axes: .vertical)
            Divider()
            HStack {
                Button("Turn all off") { options = MonitorCaptureSettings(); recordAudio = false }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply to plan") {
                    var updated = plan
                    if !options.training {
                        options.trainingAudio = false
                        options.trainingDetail = false
                        options.trainingIQ = false
                        options.trainingPreview = false
                        options.trainingDigital = nil
                    }
                    if !plan.isBandDiscovery { options.trainingDigital = nil }
                    updated.captures = options
                    updated.recordAudio = !plan.isBandDiscovery && recordAudio
                    accept(updated)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 515, height: 565).studioDetailCanvas(layout == .studio)
    }

    private func number(_ label: String, _ value: Binding<Int>, in range: ClosedRange<Int>) -> some View {
        HStack {
            Text(label)
            Spacer()
            let bounded = Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) })
            TextField(label, value: bounded, format: .number.grouping(.never))
                .labelsHidden().multilineTextAlignment(.trailing).frame(width: 70)
            Stepper(label, value: bounded, in: range).labelsHidden()
        }
    }
}
