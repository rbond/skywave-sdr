import AppKit
import SwiftUI

@MainActor struct RadtelCableAudioActivityBanner: View {
    @ObservedObject var receiver: RadtelCableAudio
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Label("Radtel · USB Cable Audio", systemImage: "speaker.wave.2").font(.headline)
                Text(receiver.status).font(.caption).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(receiver.stopping ? "Stopping" : receiver.saving ? "Saving recording" : receiver.starting ? "Starting" : receiver.source?.label ?? "Waiting").font(.caption)
            Button("Open") {
                UserDefaults.standard.set(receiver.radioID.uuidString, forKey: "ReceiverDeskPhysicalRadio")
                UserDefaults.standard.set(ReceiverDeskSource.radtel.rawValue, forKey: "ReceiverDeskSource")
                openWindow(id: "receiver")
            }
            Button("Stop Audio") { receiver.stop() }.disabled(!receiver.active || receiver.stopping)
        }.padding(10).background(.cyan.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Keep drafts, review sheets and cancellation with the Link across layout changes.
@MainActor struct RadtelCableAudioView: View {
    @ObservedObject var model: RadtelCableAudio
    @ObservedObject var session: FerriteRadioSession
    @ObservedObject private var tuning: FerriteTuningModel
    private let aprs: RadtelAPRS?
    @Environment(\.receiverDeskLayout) private var layout
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    @State private var slot = 0
    @State private var frequency = ""
    @State private var mode: FerriteReceiveMode?
    @State private var edited = false
    @State private var inputError: String?
    @State private var reviewSheet = false
    @State private var diagnostics = false
    @State private var showsSquelch = false
    init(model: RadtelCableAudio, session: FerriteRadioSession, aprs: RadtelAPRS? = nil) {
        self.model = model; self.session = session; self.aprs = aprs
        _tuning = ObservedObject(wrappedValue: session.tuning)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if layout == .studio {
                StudioRadtelWorkspace(model: model, session: session, tuning: tuning, aprs: aprs,
                    slot: slot, frequency: frequencyDraft, mode: modeDraft, inputError: inputError,
                    choose: choose, review: prepare, squelch: openSquelch, diagnostics: { diagnostics = true })
            } else {
                classicWorkspace
            }
        }
        .onAppear { fill() }
        .onChange(of: session.state) { _, _ in if !edited { fill() } }
        .onChange(of: tuning.review?.id) { _, id in if id != nil { reviewSheet = true } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { session.invalidateTuning(); tuning.cancelReview(); reviewSheet = false } }
        .onDisappear { tuning.cancelReview() }
        .sheet(isPresented: $reviewSheet, onDismiss: { tuning.cancelReview() }) {
            RadtelTuneReviewView(session: session, tuning: tuning, reviewSheet: $reviewSheet)
        }
        .sheet(isPresented: $showsSquelch) { FerriteSquelchView(session: session, slot: slot) }
        .sheet(isPresented: $diagnostics) {
            RadioDiagnosticsView(targets: model.hub.diagnosticTargets,
                initialID: "ferrite:\(model.link?.endpoint.id ?? session.endpoint.id)", showsDone: true)
        }
    }
    private var frequencyDraft: Binding<String> {
        Binding(get: { frequency }, set: { frequency = $0; edited = true; changed() })
    }
    private var modeDraft: Binding<FerriteReceiveMode?> {
        Binding(get: { mode }, set: { mode = $0; edited = true; changed() })
    }
    private func openSquelch() { tuning.cancelReview(); showsSquelch = true }
    private var classicWorkspace: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Radtel · Ferrite", systemImage: "antenna.radiowaves.left.and.right").font(.headline)
                Spacer()
                Button("Receiver Setup") { openWindow(id: "receiver-setup") }
                Button("Diagnostics", systemImage: "stethoscope") { diagnostics = true }
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("\(session.identity?.firmware ?? "") · \(session.endpoint.kind == .usbSerial ? "USB Link" : "Bluetooth Link · state/tuning/GPS")")
                        Spacer()
                        if let state = session.state {
                            Text("\(state.batteryPercent)% · \(String(format: "%.2f", Double(state.batteryMillivolts)/1000)) V · GPS \(["off","searching","fix"][Int(state.gps)]) · \(state.satellites) satellites")
                        }
                    }
                    if let state = session.state {
                        let fresh = session.phase == .live && state.isFresh(at: context.date)
                        Text("\(fresh ? "Live" : "Last read · Not current") · \(state.readAt.formatted(date: .omitted, time: .standard))")
                            .foregroundStyle(fresh ? Color.green : .orange)
                    }
                }
            }.font(.caption).foregroundStyle(.secondary)
            GroupBox {
                VStack(spacing: 9) {
                    ForEach(session.state?.slots ?? []) { value in
                        HStack(spacing: 10) {
                            Button(value.label) { choose(value.id) }
                                .buttonStyle(.bordered).tint(slot == value.id ? .accentColor : nil)
                                .accessibilityLabel("Select Band \(value.label) controls")
                                .accessibilityAddTraits(slot == value.id ? .isSelected : [])
                                .disabled(tuning.applying)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(String(format: "%.6f MHz", Double(value.frequencyHz)/1_000_000)).monospacedDigit()
                                Text("\(value.source) · \(value.modeLabel)\(value.name.isEmpty ? "" : " · \(value.name)")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(value.flags & 128 != 0 ? "Off" : session.state?.activeSlot == value.id ? "Active" : "Other slot")
                                if model.source?.slot == value.id {
                                    Label("Audio · Listening", systemImage: "speaker.wave.2.fill").foregroundStyle(.green)
                                }
                                if value.flags & 16 != 0 { Text("APRS held") }
                                if value.flags & 4 != 0 { Text("Squelch open") }
                                if value.flags & 2 != 0 { Text("Scanning") }
                                if value.flags & 8 != 0 { Text("Radio transmitting").foregroundStyle(.orange) }
                                if value.flags & 64 != 0 { Text("Muted") }
                                if let signal = value.signalDBm { Text("\(signal) dBm") }
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("Controls: Band \(["A","B","C"][slot]) · Audio follows the radio")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(alignment: .bottom, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Frequency · MHz").font(.caption)
                        TextField("MHz", text: frequencyDraft).textFieldStyle(.roundedBorder)
                            .onSubmit { prepare() }
                    }.frame(minWidth: 110, maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Mode").font(.caption)
                        Picker("Mode", selection: modeDraft) {
                            if mode == nil { Text("Select mode…").tag(Optional<FerriteReceiveMode>.none) }
                            ForEach(FerriteReceiveMode.allCases) { Text($0.label).tag(Optional($0)) }
                        }.labelsHidden().frame(width: 110)
                    }
                    Button(tuning.applying ? "Applying…" : tuning.busy ? "Reading…" : "Review Tune…", action: prepare)
                        .disabled(tuning.busy || session.phase != .live || model.starting || model.stopping)
                }.disabled(tuning.applying)
                if let result = inputError ?? tuning.result { Text(result).font(.caption).foregroundStyle(.secondary) }
                Text("Review changes only this slot's VFO frequency and mode. Saved channels and the active slot remain separate. APRS-held, scanning and unsupported slots cannot be tuned here.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button("Squelch…", action: openSquelch)
                    .disabled(tuning.busy || model.starting || model.stopping || session.phase != .live)
                Text("Radio squelch · selected VFO band").font(.caption).foregroundStyle(.secondary)
            }
            audioControls
            audioPlots
        }
    }
    private func choose(_ value: Int) { guard !tuning.applying else { return }; changed(); slot = value; fill() }
    private func fill() {
        guard let value = session.state?.slots[slot] else { return }
        frequency = String(format: "%.6f", Double(value.frequencyHz)/1_000_000)
        mode = FerriteReceiveMode(rawValue: value.mode)
        edited = false
    }
    private func changed() { inputError = nil; tuning.cancelReview() }
    private func prepare() {
        guard !tuning.busy, !model.starting, !model.stopping else { return }
        guard let mode else { inputError = "Select a supported receive mode before reviewing a tune."; return }
        do { inputError = nil; tuning.prepare(try .init(slot: slot, mhz: frequency, mode: mode)) }
        catch { inputError = error.localizedDescription }
    }
    private var audioControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(model.source.map { "Listening · \($0.label)" } ?? (model.active ? "Cable audio · Waiting" : "Cable audio"), systemImage: "speaker.wave.2")
                    .font(.headline)
                Spacer()
                Button(model.stopping ? "Stopping…" : model.active ? "Stop Audio" : "Start Audio") {
                    if model.active { model.stop() } else { model.start() }
                }.disabled(model.stopping || (!model.active && (model.saving || model.blocker != nil)))
            }
            Text(model.active ? model.status : (model.problem ? model.status : model.blocker ?? model.status))
                .font(.callout).foregroundStyle(model.problem ? Color.orange : .secondary)
            if let source = model.source, let frequency = source.frequencyHz {
                Text("\(String(format: "%.6f", Double(frequency)/1_000_000)) MHz · \(source.mode ?? "Mode unknown") · Last-read radio state")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button(model.recording ? "Stop & Save" : model.saving ? "Saving…" : "Record") {
                    if model.recording { model.stopRecording() } else { model.startRecording() }
                }.disabled(model.saving || (!model.recording && (!model.active || model.starting || model.stopping)))
                Toggle("Mac Mute", isOn: $model.muted).toggleStyle(.button)
                    .help("Mutes Mac playback. Radio speaker volume and recorded samples are unchanged.")
                Slider(value: $model.volume, in: 0...1) { Text("Volume") }.frame(minWidth: 80, maxWidth: 180)
                PlaybackEqualizerButton(equalizer: model.playbackEqualizer, sampleRate: 12_000)
                Text("12 kHz · Mono · µ-law").font(.caption).foregroundStyle(.secondary)
            }
            Button("Recordings…") { NSWorkspace.shared.open(model.recordingsFolder) }
                .controlSize(.small).disabled(!FileManager.default.fileExists(atPath: model.recordingsFolder.path))
            if let message = model.recordingStatus {
                HStack {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                    if let folder = model.savedFolder { Button("Show Recording") { NSWorkspace.shared.open(folder) }.controlSize(.small) }
                }
            }
            Text("USB Link carries audio. Keep KISS off Cable. Recordings capture decoded audio before Mac volume, mute and EQ. Source changes, gaps and quiet periods start new WAV parts. Bluetooth audio and iPhone relay are not enabled.")
                .font(.caption).foregroundStyle(.secondary)
            if model.active {
                Text("\(model.blocks) audio blocks · \(model.missingSequences) missing sequence numbers · \(model.rejectedSequences) duplicate/out-of-order frames")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
    private var audioPlots: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text("Audio Spectrum").font(.headline); Spacer(); Text("Relative dBFS").font(.caption).foregroundStyle(.secondary) }
            SpectrumView(bins: model.spectrum, tuningPosition: 0)
                .frame(height: 120)
                .accessibilityLabel("Received audio spectrum, zero to six kilohertz")
                .accessibilityValue(model.spectrum.isEmpty ? "No current audio" : "Live audio")
            HStack { Text("0"); Spacer(); Text("2"); Spacer(); Text("4"); Spacer(); Text("6 kHz") }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Text("Audio Waterfall · Newest at top").font(.headline)
            WaterfallView(rows: model.rows, historyDepth: 100)
                .frame(height: 100)
                .accessibilityLabel("Received audio waterfall, cleared on source or tuning changes")
                .accessibilityValue(model.rows.isEmpty ? "No current audio history" : "Audio history, newest at top")
            Text("One radio-reported audio source · RF I/Q unavailable · Plots clear when source, last-read tuning or continuity changes.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

@MainActor struct RadtelTuneReviewView: View {
    @ObservedObject var session: FerriteRadioSession
    @ObservedObject var tuning: FerriteTuningModel
    @Binding var reviewSheet: Bool
    @Environment(\.studioMapDetail) private var studio

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let review = tuning.review {
                if studio {
                    StudioToolHeading(title: "Review Tune · Band \(review.input.slotLabel)", symbol: "dial.medium",
                                      subtitle: "Radtel · \(review.hardwareIdentity.suffix(6).uppercased()) · \(session.endpoint.kind == .usbSerial ? "USB" : "Bluetooth")")
                } else {
                    Text("Review Tune · Band \(review.input.slotLabel)").font(.title2)
                    Text("Radtel · \(review.hardwareIdentity.suffix(6).uppercased()) · \(session.endpoint.kind == .usbSerial ? "USB" : "Bluetooth")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Current · \(String(format: "%.6f", Double(review.before.frequency10Hz)/100_000)) MHz · \(FerriteReceiveMode(rawValue: review.before.mode)?.label ?? "Other mode") · \(review.before.channel.map { "Channel \(Int($0)+1)" } ?? "VFO")")
                Text("Proposed · \(review.input.frequencyText) MHz · \(review.input.mode.label) · VFO").font(.headline)
                    .frame(maxWidth: studio ? .infinity : nil, alignment: .leading)
                    .studioDetailPanel(studio)
                Text("Only this slot is changed. A saved channel is retained, and the radio still selects which slot supplies audio. Existing VFO power, tones and repeater settings apply; check them before transmitting.")
                    .font(.callout).foregroundStyle(.secondary)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    HStack {
                        Text(context.date < review.expiresAt ? "Review expires in \(max(0,Int(review.expiresAt.timeIntervalSince(context.date)))) s" : "Review expired")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(tuning.applying ? "Applying & verifying…" : "Apply Tune") { tuning.apply(review) }
                            .buttonStyle(.borderedProminent).disabled(tuning.busy || context.date >= review.expiresAt)
                    }
                }
            } else {
                Text(tuning.result ?? "Review ended.").font(.headline)
            }
            if let result = tuning.result { Text(result).font(.callout).foregroundStyle(.secondary) }
            HStack { Spacer(); Button("Done") { reviewSheet = false }.disabled(tuning.applying) }
        }.padding(20).frame(width: 460).frame(minHeight: 320)
        .studioDetailCanvas(studio)
        .interactiveDismissDisabled(tuning.applying)
    }
}
