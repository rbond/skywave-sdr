import SwiftUI

/// Keep a draft separate from the continuously refreshed status. Only the
/// confirmation button can apply it, and only to the original receiver/band.
struct LiveTuningDraft {
    let receiverID: String?
    let band: Int?
    var text: String
    var mode: String
    private var replaceNext = true

    init(_ radio: RemoteRadioStatus) {
        receiverID = radio.selectedReceiverID
        band = radio.listeningBand
        text = PhoneTuningReadout.digits(radio.frequency)
        mode = radio.mode
    }

    mutating func press(_ key: String) {
        if (replaceNext && key != "Delete") || key == "Clear" { text = "" }
        replaceNext = false
        if key == "Clear" { return }
        if key == "Delete" {
            if !text.isEmpty { text.removeLast() }
        } else if key == "." {
            if !text.contains(".") { text = (text.isEmpty ? "0" : text) + "." }
        } else if key.count == 1, key.first?.isNumber == true {
            if let dot = text.firstIndex(of: ".") {
                guard text[dot...].count <= 6 else { return }
            } else if text.count >= 4 { return }
            text += key
        }
    }

    func frequency(for radio: RemoteRadioStatus) -> UInt32? {
        guard receiverID == radio.selectedReceiverID, band == radio.listeningBand,
              radio.canControl, radio.dstarAudio == nil, radio.modes.contains(mode),
              let mhz = Double(text), mhz.isFinite else { return nil }
        let hz = (mhz * 1_000_000).rounded()
        guard hz >= Double(radio.minimumFrequency), hz <= Double(radio.maximumFrequency) else { return nil }
        return UInt32(hz)
    }
}

struct LiveTuneSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: LiveTuningDraft
    let radio: RemoteRadioStatus
    let commit: (LiveTuningDraft) -> Void

    init(radio: RemoteRadioStatus, commit: @escaping (LiveTuningDraft) -> Void) {
        self.radio = radio
        self.commit = commit
        _draft = State(initialValue: LiveTuningDraft(radio))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack {
                    PhoneLive.title("Tune frequency")
                    Spacer()
                    Button("Cancel") { dismiss() }.frame(minHeight: 44)
                }
                HStack {
                    Text(draft.text.isEmpty ? "—" : draft.text)
                        .font(.system(.title, design: .monospaced, weight: .bold))
                        .lineLimit(1).minimumScaleFactor(0.5).foregroundStyle(PhoneLive.accent)
                    Spacer()
                    Text("MHz").font(.subheadline).foregroundStyle(PhoneLive.secondary)
                    Button { draft.press("Delete") } label: {
                        Image(systemName: "delete.left").frame(width: 44, height: 44)
                    }.accessibilityLabel("Delete digit")
                }
                .padding(.leading, 12).padding(6)
                .background(PhoneLive.canvas, in: RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(PhoneLive.accent.opacity(0.55)) }
                HStack {
                    Text("Mode")
                    Spacer()
                    Picker("Mode", selection: $draft.mode) {
                        ForEach(radio.modes, id: \.self) { Text($0).tag($0) }
                    }.labelsHidden().accessibilityLabel("Mode")
                }
                Group {
                    if !draft.text.isEmpty && draft.frequency(for: radio) == nil {
                        Text("Enter \(PhoneTuningReadout.digits(radio.minimumFrequency))–\(PhoneTuningReadout.digits(radio.maximumFrequency)) MHz and an available mode.")
                            .foregroundStyle(PhoneLive.amber)
                    } else {
                        Text("Currently \(PhoneTuningReadout.digits(radio.frequency)) MHz · \(radio.mode)")
                            .foregroundStyle(PhoneLive.secondary)
                    }
                }
                .font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 8) {
                    ForEach(["1","2","3","4","5","6","7","8","9",".","0","Clear"], id: \.self) { key in
                        Button { draft.press(key) } label: {
                            Text(key).font(key == "Clear" ? .subheadline : .title2)
                                .foregroundStyle(key == "Clear" ? PhoneLive.accent : PhoneLive.text)
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(PhoneLive.border, in: RoundedRectangle(cornerRadius: 11))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(key == "." ? "Decimal point" : key)
                    }
                }
                if radio.listeningBand != nil && !radio.running {
                    Text("Start & Tune selects VFO. Your saved channels stay intact.")
                        .font(.footnote).foregroundStyle(PhoneLive.secondary)
                }
                Button {
                    commit(draft)
                    dismiss()
                } label: {
                    Text(radio.running ? "Tune" : radio.listeningBand == nil ? "Start receiver" : "Start & Tune")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 46)
                }
                .buttonStyle(LiveActionStyle()).disabled(draft.frequency(for: radio) == nil)
            }
            .padding(16)
        }
        .background(PhoneLive.surface.ignoresSafeArea())
        .presentationDetents([.height(552), .large])
        .presentationDragIndicator(.visible)
    }
}

struct LiveActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var foreground: Color = PhoneLive.canvas
    var background: Color = PhoneLive.accent

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12).frame(minHeight: 44)
            .foregroundStyle(foreground)
            .background(background, in: RoundedRectangle(cornerRadius: 10))
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
    }
}

struct LiveReceiverPicker: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("remoteRadioDirectRadtel") private var directRadtel = false
    @ObservedObject var client: RemoteClient
    let radio: RemoteRadioStatus
    let direct: () -> Void
    @State private var confirmStop = false

    var body: some View {
        NavigationStack {
            List {
                Section("Through Mac") {
                    if let receivers = radio.receivers, !receivers.isEmpty {
                        ForEach(receivers) { receiver in
                            Button {
                                directRadtel = false
                                if receiver.id != radio.selectedReceiverID { client.selectReceiver(receiver.id) }
                                dismiss()
                            } label: {
                                HStack {
                                    PhoneLive.icon("radio")
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(receiver.name).font(.headline)
                                        Text(receiver.detail).font(.caption).foregroundStyle(PhoneLive.secondary)
                                    }
                                    Spacer()
                                    if receiver.id == radio.selectedReceiverID {
                                        Image(systemName: "checkmark").accessibilityLabel("Selected")
                                    }
                                }
                            }
                            .disabled(!receiver.available || !client.receiverSelectionSupported)
                        }
                    } else {
                        Button(radio.receiver) { directRadtel = false; dismiss() }
                    }
                }
                Section("Direct Bluetooth") {
                    Button { dismiss(); direct() } label: {
                        Label("Radtel", systemImage: "dot.radiowaves.left.and.right")
                    }
                }
                if radio.running, radio.dstarAudio == nil {
                    Section {
                        Button("Stop selected receiver", role: .destructive) { confirmStop = true }
                            .disabled(!radio.canControl)
                    } footer: {
                        Text("To silence only this iPhone, use Mute on the receiver desk.")
                    }
                }
            }
            .scrollContentBackground(.hidden).background(PhoneLive.canvas.ignoresSafeArea())
            .navigationTitle("Receiver").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Stop \(radio.receiver) on the Mac for everyone?", isPresented: $confirmStop, titleVisibility: .visible) {
                Button("Stop receiver", role: .destructive) {
                    guard client.radio?.selectedReceiverID == radio.selectedReceiverID else { return }
                    client.stopRadio()
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct LiveEqualizerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let equalizer: PlaybackEqualizer
    let receiver: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    PhoneLive.title("Equalizer")
                    Spacer()
                    Button("Done") { dismiss() }.frame(minHeight: 44)
                }
                PlaybackEqualizerPanel(equalizer: equalizer, sampleRate: 48_000,
                                       phoneReceiver: receiver, accent: PhoneLive.accent)
                    .tint(PhoneLive.accent)
                    .livePanel(padding: 12)
                Text("These settings affect only this receiver on your iPhone. Your Mac keeps its own EQ.")
                    .font(.footnote).foregroundStyle(PhoneLive.secondary)
            }.padding(16)
        }
        .background(PhoneLive.surface.ignoresSafeArea())
        .presentationDetents([.height(570), .large])
        .presentationDragIndicator(.visible)
    }
}

struct LiveDisplaySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var zoom: Int
    @AppStorage("liveWaterfallPalette") private var palette = LivePalette.ocean

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    PhoneLive.title("Display")
                    Spacer()
                    Button("Done") { dismiss() }.frame(minHeight: 44)
                }
                Text("Waterfall palette").font(.headline)
                Picker("Waterfall palette", selection: $palette) {
                    ForEach(LivePalette.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                Text("Zoom").font(.headline)
                Picker("Zoom", selection: $zoom) {
                    ForEach([1, 2, 4], id: \.self) { Text("\($0)×").tag($0) }
                }.pickerStyle(.segmented)
                Text("Zoom changes the visible range on this iPhone. Both plots share the same frequency scale.")
                    .font(.footnote).foregroundStyle(PhoneLive.secondary)
            }.padding(16)
        }
        .background(PhoneLive.surface.ignoresSafeArea())
        .presentationDetents([.height(325), .large])
        .presentationDragIndicator(.visible)
    }
}
