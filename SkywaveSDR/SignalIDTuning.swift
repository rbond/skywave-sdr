import SwiftUI

extension SignalReference {
    var activityLabel: String {
        if categories.contains("Inactive") { return "Inactive" }
        if categories.contains("Active") { return "Active" }
        return "Activity unknown"
    }

    var listedFrequencies: [Double] {
        Array(Set(frequencies.filter { $0.isFinite && $0 > 0 })).sorted()
    }

}

struct SignalDial {
    let frequency: UInt32
    let mode: ReceiverMode

    static func parseMHz(_ input: String, within range: ClosedRange<Double>?) -> UInt32? {
        guard let mhz = Double(input.trimmingCharacters(in: .whitespacesAndNewlines)),
              let hz = UInt32(exactly: (mhz * 1e6).rounded()), hz > 0,
              range?.contains(Double(hz)) ?? true else { return nil }
        return hz
    }

    @MainActor func issue(_ session: RadioSession) -> String? {
        if session.listeningBusy { return "Receiver Desk is busy." }
        guard let receiver = session.listeningReceiver, !session.phoneOwns(receiver) else {
            return "Select an available SDR in Receiver Desk."
        }
        return session.receptionIssue(frequency, mode: mode, receiver: receiver)
    }

    @MainActor func tune(_ session: RadioSession) {
        guard issue(session) == nil else { return }
        session.listen(frequency, mode: mode)
    }
}

struct SignalTuningView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    let entry: SignalReference
    let observed: Double
    let measured: Double?
    let busy: Bool
    @State private var selected: Double?
    @State private var manualMode: ReceiverMode?
    @State private var asRange: Bool?
    @State private var typed: String?
    @Environment(\.openWindow) private var openWindow

    private var choices: [Double] { entry.listedFrequencies }
    private var range: ClosedRange<Double>? {
        guard choices.count == 2, asRange ?? entry.knownRange else { return nil }
        return choices[0]...choices[1]
    }
    private var initial: Double? {
        if let range { return range.contains(observed) ? observed.rounded() : nil }
        if choices.isEmpty { return observed > 0 ? observed.rounded() : nil }
        return choices.min { abs($0 - observed) < abs($1 - observed) }
    }
    private var input: String {
        typed ?? initial.map { String(format: "%.6f", $0 / 1e6) } ?? ""
    }
    private var frequency: UInt32? {
        if range != nil || choices.isEmpty { return SignalDial.parseMHz(input, within: range) }
        return (selected ?? initial).flatMap { UInt32(exactly: $0.rounded()) }
    }
    private var suggested: SignalRecommendation? {
        guard let frequency, !entry.unidentified, let mode = entry.receiverMode(frequency) else { return nil }
        return SignalRecommendation(frequency: frequency, mode: mode, widths: entry.widths, measured: measured)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if studio {
                StudioSectionHeader(title: "Receiver tuning", symbol: "slider.horizontal.3")
                    .foregroundStyle(StudioDeskColors.highlight)
            }
            if choices.count == 2 {
                HStack {
                    Picker("Interpret as", selection: Binding(get: { asRange ?? entry.knownRange }, set: {
                        asRange = $0; selected = nil; typed = nil
                    })) {
                        Text("Two values").tag(false)
                        Text("Range").tag(true)
                    }.pickerStyle(.segmented).fixedSize()
                }
                if !entry.knownRange {
                    Text("The wiki lists two values. Choose Range if they represent limits.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if range != nil || choices.isEmpty {
                if let range {
                    Text("\(SignalReference.hz(range.lowerBound)) – \(SignalReference.hz(range.upperBound))")
                        .monospacedDigit().fontWeight(.medium)
                } else { Text("No frequency listed").foregroundStyle(.secondary) }
                HStack {
                    Text("Frequency (MHz)")
                    TextField("Enter MHz", text: Binding(get: { input }, set: { typed = $0 }))
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 170)
                    if let initial {
                        Button("Use observed") { typed = String(format: "%.6f", initial / 1e6) }
                    }
                }
            } else if let value = selected ?? initial, let index = choices.firstIndex(of: value) {
                HStack {
                    Picker("Listed value", selection: Binding(get: { value }, set: { selected = $0 })) {
                        ForEach(choices, id: \.self) { Text(SignalReference.hz($0)).tag($0) }
                    }.frame(maxWidth: 290)
                    if choices.count > 1 {
                        Button("Previous", systemImage: "chevron.left") {
                            if index > 0 { selected = choices[index - 1] }
                        }.labelStyle(.iconOnly).disabled(index == 0)
                        Text("\(index + 1) / \(choices.count)").monospacedDigit().font(.caption)
                        Button("Next", systemImage: "chevron.right") {
                            if index + 1 < choices.count { selected = choices[index + 1] }
                        }.labelStyle(.iconOnly).disabled(index + 1 >= choices.count)
                    }
                }
            }
            manual
            if let suggested {
                SignalApplyView(session: session, suggestion: suggested, busy: busy)
            }
            if !entry.unidentified, let decoder = entry.decoder {
                Button("Open \(decoder.title)") {
                    if let mode = FTDigitalMode(rawValue: entry.name), let frequency, frequency <= 2_000_000_000 {
                        SignalDecoderRoute.shared.request = .init(mode: mode, frequency: frequency)
                    }
                    openWindow(id: decoder.window)
                }
            }
        }
        .frame(maxWidth: studio ? .infinity : nil, alignment: .leading)
        .studioToolPanel(studio)
    }

    private var manual: some View {
        let mode = manualMode ?? suggested?.mode ?? session.radio.settings().mode
        let modes = ReceiverMode.allCases.filter { $0 != .adsb && $0 != .ais }
        let effective = modes.contains(mode) ? mode : ReceiverMode.broadcastFM
        let dial = frequency.map { SignalDial(frequency: $0, mode: effective) }
        let issue = dial?.issue(session)
        let invalid = range == nil ? "Choose a valid receiver frequency." : "Enter a frequency inside the range."
        let tuneIssue = busy ? "Wait for Signal ID to finish analyzing before tuning." : (dial == nil ? invalid : issue)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Picker("Listen in", selection: Binding(get: { effective }, set: { manualMode = $0 })) {
                    ForEach(modes) { Text($0.rawValue).tag($0) }
                }.frame(maxWidth: 290)
                Button("Tune") { dial?.tune(session) }
                    .disabled(tuneIssue != nil)
                    .help(tuneIssue ?? "Listen using this mode and its existing channel filter.")
                SkywaveHelpButton(.idTune, status: tuneIssue, compact: true)
            }
            if dial == nil {
                Text(invalid).foregroundStyle(.secondary).font(.caption)
            } else if let issue {
                if issue != suggested?.issue(session) {
                    Text(issue).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Tune keeps the selected mode’s filter. Audio may be unintelligible in a different mode.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
