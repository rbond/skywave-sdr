import SwiftUI

struct PhoneSSTVView: View {
    @ObservedObject var client: RemoteClient
    @ObservedObject var receiver: SSTVReceiver
    @State private var window = UUID()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.studioMapDetail) private var studio
    @Environment(\.phoneLive) private var live

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        Label(client.listening ? "Mac Live Audio" : "Microphone",
                              systemImage: client.listening ? "desktopcomputer" : "mic")
                            .font(.headline)
                        if client.listening, let radio = client.radio {
                            Text("\(radio.receiver) · \(PhoneTuningReadout.digits(radio.frequency)) MHz · \(radio.mode)")
                                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        LabeledContent("SSTV mode") {
                            Picker("SSTV mode", selection: $receiver.manualMode) {
                                Text("Automatic").tag(nil as SSTVMode?)
                                ForEach(SSTVMode.supported, id: \.vis) { mode in
                                    Text(mode.name).tag(Optional(mode))
                                }
                            }
                            .pickerStyle(.menu).labelsHidden()
                            .tint(live ? PhoneLive.accent : PhoneStudio.accent)
                            .disabled(receiver.active)
                        }
                    }
                    preview
                    VStack(alignment: .leading, spacing: 8) {
                        Text(receiver.status).font(.headline)
                        if let mode = receiver.mode {
                            ProgressView(value: Double(receiver.rows), total: Double(mode.height)) {
                                Text("\(mode.name) · \(receiver.rows) of \(mode.height) lines")
                                    .font(.subheadline.monospacedDigit())
                            }
                        }
                        if let level = receiver.level {
                            HStack {
                                Text("Input")
                                ProgressView(value: level + 60, total: 60)
                                    .accessibilityHidden(true)
                                Text("\(Int(level.rounded())) dBFS").monospacedDigit()
                            }
                            .font(.caption).foregroundStyle(.secondary)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    Button {
                        if receiver.active { receiver.stop() } else { client.startSSTV(from: window) }
                    } label: {
                        Label(receiver.active ? "Stop Decoding" : "Start Decoding",
                              systemImage: receiver.active ? "stop.fill" : "play.fill")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(receiver.active ? .red : live ? PhoneLive.accent : PhoneStudio.accent)
                    .disabled(scenePhase != .active)
                    if !receiver.active, let image = receiver.image {
                        let picture = Image(decorative: image, scale: 1)
                        ShareLink(item: picture, preview: SharePreview("SSTV", image: picture)) {
                            Label("Share Picture", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity, minHeight: 32)
                        }
                        .buttonStyle(.bordered)
                    }
                    Text("Automatic can join a picture in progress by timing repeated sync pulses. If you know the mode, choose it before starting. Missed lines can’t be restored.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text(client.listening
                         ? "Keep Live Audio on and stay tuned. For a full picture, start before the opening tones."
                         : "Place the microphone near your radio’s speaker. To use a Mac receiver instead, turn on Live Audio in Radio.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: 560)
                .padding()
                .frame(maxWidth: .infinity)
            }
            .background(live ? PhoneLive.canvas : studio ? PhoneStudio.canvas : Color(uiColor: .systemBackground))
            .navigationTitle("SSTV Decode")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .onDisappear { if receiver.owner == window { receiver.stop() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, receiver.owner == window { receiver.stop("Decoding stopped in the background.") }
        }
    }

    private var preview: some View {
        RoundedRectangle(cornerRadius: 12).fill(PhoneLive.canvas)
            .aspectRatio(4 / 3, contentMode: .fit)
            .overlay {
                if let image = receiver.image {
                    Image(image, scale: 1, label: Text("Received SSTV picture"))
                        .resizable().interpolation(.none).scaledToFit()
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: receiver.active ? "waveform" : "photo")
                            .font(.largeTitle).foregroundStyle(PhoneLive.accent)
                        Text("Slow-scan TV").font(.subheadline.weight(.medium)).foregroundStyle(PhoneLive.secondary)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(PhoneLive.border) }
    }
}
