import SwiftUI

/// Modal controls leave Receiver Desk's saved splits, card order and sizing alone.
@MainActor struct FerriteTuningView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var session: FerriteRadioSession
    @ObservedObject private var model: FerriteTuningModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var slot = 0
    @State private var mhz = ""
    @State private var mode = FerriteReceiveMode.fm
    @State private var inputError: String?
    @State private var showsSquelch = false

    init(session: FerriteRadioSession) {
        self.session = session; _model = ObservedObject(wrappedValue: session.tuning)
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Radtel RT-950 Pro · \(session.identity?.hardwareIdentity?.suffix(6).uppercased() ?? "Unverified")")
                        .font(.headline)
                    Text(session.endpoint.kind == .usbSerial ? "USB programming cable" : "Bluetooth LE")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Picker("Slot to tune", selection: $slot) {
                        ForEach(0..<3) { Text(["A", "B", "C"][$0]).tag($0) }
                    }.pickerStyle(.segmented).disabled(model.busy)
                    Text("Select the slot to edit. The radio’s active slot stays as it is.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Squelch…") { model.cancelReview(); showsSquelch = true }
                        .disabled(model.busy || session.phase != .live)
                    TextField("Frequency in MHz", text: $mhz).textFieldStyle(.roundedBorder)
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                        .disabled(model.busy)
                    Picker("Receive mode", selection: $mode) {
                        ForEach(FerriteReceiveMode.allCases) { Text($0.label).tag($0) }
                    }.disabled(model.busy)
                    Text("18–630 or 756–1300 MHz · 10 Hz increments. Scanning, APRS-held and broadcast slots must be released on the radio first.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button(model.busy ? (model.applying ? "Applying & verifying…" : "Reading current settings…") : "Review Tuning") {
                        do { inputError = nil; model.prepare(try FerriteTuneInput(slot: slot, mhz: mhz, mode: mode)) }
                        catch { inputError = error.localizedDescription }
                    }.disabled(model.busy || session.phase != .live)
                    if model.busy { ProgressView().controlSize(.small) }
                    if let review = model.review {
                        reviewCard(review)
                    }
                    if let message = inputError ?? model.result {
                        Text(message).font(.callout).textSelection(.enabled)
                    }
                    Text("Apply tunes the VFO and may switch this slot out of a saved channel. Saved channels are not edited. Existing VFO power, tones and repeater settings, plus the radio’s band defaults, apply. Review those on the handheld before transmitting. Closing this sheet or stopping the connection does not undo an applied change.")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .studioDetailPanel(studio, padding: 14)
                    .padding(studio ? 12 : 20)
            }
            .studioDetailPage("Tune Radtel", symbol: "dial.medium", subtitle: "Review a frequency and receive mode for one slot")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(model.applying)
                }
            }
        }
        #if os(macOS)
        .frame(width: 460, height: 620)
        #endif
        .interactiveDismissDisabled(model.applying)
        .sheet(isPresented: $showsSquelch) { FerriteSquelchView(session: session, slot: slot) }
        .onAppear { fillFromRadio() }
        .onChange(of: slot) { _, _ in changed(); fillFromRadio() }
        .onChange(of: mhz) { _, _ in changed() }
        .onChange(of: mode) { _, _ in changed() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { session.invalidateTuning(); model.cancelReview() }
        }
        .onDisappear { model.cancelReview() }
    }
    private func changed() { inputError = nil; model.cancelReview() }
    private func fillFromRadio() {
        guard let value = session.state?.slots[slot] else { return }
        mhz = String(format: "%.6f", Double(value.frequencyHz) / 1_000_000)
        mode = FerriteReceiveMode(rawValue: value.mode) ?? .fm
    }
    private func reviewCard(_ review: FerriteTuningReview) -> some View {
        GroupBox("Review · Slot \(review.input.slotLabel)") {
            VStack(alignment: .leading, spacing: 10) {
                let source = review.before.channel.map { "Channel \(Int($0) + 1)" } ?? "VFO"
                Text("\(String(format: "%.6f", Double(review.before.frequency10Hz) / 100_000)) MHz · \(FerriteReceiveMode(rawValue: review.before.mode)?.label ?? "Other mode") · \(source)")
                    .foregroundStyle(.secondary)
                Text("→ \(review.input.frequencyText) MHz · \(review.input.mode.label) · VFO").font(.headline)
                    .studioDetailPanel(studio, padding: 8)
                if review.before.channel != nil {
                    Text("This changes the slot from its saved channel to VFO.").font(.callout)
                }
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let valid = context.date < review.expiresAt
                    VStack(alignment: .leading, spacing: 8) {
                        Text(valid ? "Review valid for \(max(0, Int(review.expiresAt.timeIntervalSince(context.date)))) seconds. Apply rechecks the radio." : "Review expired. Choose Review Tuning again.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Apply Reviewed Tuning") { model.apply(review) }
                            .buttonStyle(.borderedProminent).disabled(!valid || model.busy || scenePhase != .active || session.phase != .live)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
        }
    }
}

/// Uses standard UI/KEY, not the optional terminal/line-command capability.
/// VFO-only: a channel squelch edit can save that channel. Active band changes
/// are temporary, independently read back and restored before finishing.
@MainActor struct FerriteSquelchView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var session: FerriteRadioSession
    let slot: Int
    @ObservedObject private var model: FerriteSquelchModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var level = 4
    init(session: FerriteRadioSession, slot: Int) {
        self.session = session; self.slot = slot; _model = ObservedObject(wrappedValue: session.squelch)
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Band \(["A","B","C"][slot]) · \(session.endpoint.kind == .usbSerial ? "USB Link" : "Bluetooth Link")").font(.headline)
                    Text("Leave the handheld on Home with VOX and latched Monitor off. Close other control clients and do not use its keys during Read or Apply. Skywave temporarily selects Band \(["A","B","C"][slot]), opens Quick Settings and verifies the Squelch row, then restores the original active band and Home screen.")
                        .font(.callout).foregroundStyle(.secondary)
                    Text("Saved-channel, scanning, APRS-held and broadcast bands are not adjusted here. This changes radio squelch; Mac Mute and playback volume are separate.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button(model.busy ? (model.applying ? "Applying & verifying…" : "Reading…") : "Read Current Squelch") { model.read(slot: slot) }
                        .disabled(model.busy || session.phase != .live || scenePhase != .active)
                    if model.busy { ProgressView().controlSize(.small) }
                    if let reading = model.reading {
                        Text("Last read · \(reading.level == 0 ? "0 (open)" : String(reading.level))").font(.callout)
                        Picker("Squelch", selection: $level) {
                            ForEach(0...9, id: \.self) { Text($0 == 0 ? "0 · Open" : String($0)).tag($0) }
                        }.disabled(model.busy)
                        Text("0 opens squelch; higher levels reject weaker signals. Receive tones and the radio's monitor state can also affect what you hear.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Review Squelch…") { model.prepare(level: level) }.disabled(model.busy)
                    }
                    if let review = model.review {
                        GroupBox("Review · Band \(review.reading.input.slotLabel)") {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Squelch \(review.reading.level) → \(review.level == 0 ? "0 (open)" : String(review.level))").font(.headline)
                                    .studioDetailPanel(studio, padding: 8)
                                Text("Applies to this VFO only. Skywave temporarily selects Band \(review.reading.input.slotLabel), then restores Band \(["A","B","C"][review.reading.fingerprint.activeSlot]). Frequency and mode are verified unchanged. The applied level remains set after closing this sheet.")
                                    .font(.caption).foregroundStyle(.secondary)
                                TimelineView(.periodic(from: .now, by: 1)) { context in
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text("Read/review expires in \(max(0,Int(review.reading.expiresAt.timeIntervalSince(context.date)))) s").font(.caption)
                                        Button("Apply Reviewed Squelch") { model.apply(review) }
                                            .buttonStyle(.borderedProminent)
                                            .disabled(model.busy || context.date >= review.reading.expiresAt || scenePhase != .active || session.phase != .live)
                                    }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
                        }
                    }
                    if let result = model.result { Text(result).font(.callout).textSelection(.enabled) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .studioDetailPanel(studio, padding: 14)
                    .padding(studio ? 12 : 20)
            }
            .studioDetailPage("Radio Squelch", symbol: "slider.horizontal.3", subtitle: "Read and review the selected VFO level")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(model.busy) } }
        }
        #if os(macOS)
        .frame(width: 460, height: 610)
        #endif
        .interactiveDismissDisabled(model.busy)
        .onChange(of: model.reading?.id) { _, _ in if let reading = model.reading { level = reading.level } }
        .onChange(of: level) { _, _ in model.cancelReview() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { session.invalidateTuning(); model.dismiss() } }
        .onDisappear { model.dismiss() }
    }
}
