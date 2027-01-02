import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct MacSSTVView: View {
    @ObservedObject var session: RadioSession
    @StateObject private var receiver = SSTVReceiver()
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    @Environment(\.openWindow) private var openWindow
    @State private var window = UUID()
    @State private var microphone = false
    @State private var saveError: String?
    private var studio: Bool { layout == .studio }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if studio {
                    StudioToolHeading(title: "SSTV Decode", symbol: "photo.on.rectangle",
                                      subtitle: "Slow-scan television")
                } else {
                    Label("SSTV Decode", systemImage: "photo.on.rectangle").font(.title2.bold())
                }
                Spacer()
                if let image = receiver.image {
                    let picture = Image(decorative: image, scale: 1)
                    ShareLink(item: picture, preview: SharePreview("SSTV", image: picture)) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
                Button("Save PNG…", systemImage: "square.and.arrow.down", action: savePicture)
                    .disabled(receiver.image == nil)
            }
            .padding(16)
            Divider()
            HStack(spacing: 0) {
                preview
                Divider()
                ScrollView {
                    controls.padding(18)
                }
                .frame(width: 286)
                .background(studio ? StudioDeskColors.surface : Color(nsColor: .controlBackgroundColor))
            }
        }
        .frame(minWidth: 760, minHeight: 520)
        .onDisappear { receiver.stop() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            receiver.stop("Decoding stopped when the Mac went to sleep.")
        }
        .alert("Couldn’t save the picture", isPresented: Binding(get: { saveError != nil },
               set: { if !$0 { saveError = nil } })) {
            Button("OK") { saveError = nil }
        } message: { Text(saveError ?? "") }
        .studioToolWindow()
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Audio source").font(.headline)
            Picker("Audio source", selection: $microphone) {
                Text("Receiver Desk").tag(false)
                Text("Microphone").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().disabled(receiver.active)
            // The SDR worker may lock or lose a stream between session updates.
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                let ready = microphone || SSTVDeskInput.available(in: session)
                VStack(alignment: .leading, spacing: 12) {
                    Label(microphone ? "Use the Mac’s current sound input near a radio speaker." : SSTVDeskInput.label(in: session),
                          systemImage: microphone ? "mic" : "antenna.radiowaves.left.and.right")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if !ready && !receiver.active {
                        Button("Open Receiver Desk") { openWindow(id: "receiver") }
                    }
                    Picker("SSTV mode", selection: $receiver.manualMode) {
                        Text("Automatic").tag(nil as SSTVMode?)
                        ForEach(SSTVMode.supported, id: \.vis) { mode in
                            Text(mode.name).tag(Optional(mode))
                        }
                    }
                    .pickerStyle(.menu).disabled(receiver.active)
                    Button(action: toggleReception) {
                        Label(receiver.active ? "Stop Decoding" : "Start Decoding",
                              systemImage: receiver.active ? "stop.fill" : "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(!receiver.active && !ready)
                }
            }
            HStack {
                Text("Input").foregroundStyle(.secondary)
                Spacer()
                Text(receiver.level.map { "\(Int($0.rounded())) dBFS" } ?? "—").monospacedDigit()
            }
            ProgressView(value: (receiver.level ?? -60) + 60, total: 60)
                .accessibilityLabel("Audio input level")
            Divider()
            Text("Reception").font(.headline)
            Text(receiver.status).fixedSize(horizontal: false, vertical: true)
            Group {
                LabeledContent("Received mode", value: receiver.mode?.name ?? "—")
                LabeledContent("Picture", value: receiver.mode.map { "\($0.width) × \($0.height)" } ?? "—")
                LabeledContent("Lines", value: receiver.mode.map { "\(receiver.rows) of \($0.height)" } ?? "—")
            }.monospacedDigit()
            ProgressView(value: Double(receiver.rows), total: Double(receiver.mode?.height ?? 1))
                .accessibilityLabel("Decoded lines")
            Divider()
            Text("Automatic can join a picture in progress by timing repeated sync pulses. If you know the mode, choose it before starting. Missed lines can’t be restored.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var preview: some View {
        ZStack {
            StudioDeskColors.scope
            if let image = receiver.image {
                Image(image, scale: 1, label: Text("Received SSTV picture"))
                    .resizable().interpolation(.none).scaledToFit()
                    .overlay {
                        if receiver.active {
                            GeometryReader { size in
                                Color.cyan.frame(height: 1)
                                    .offset(y: size.size.height * CGFloat(receiver.rows) / CGFloat(image.height))
                            }.accessibilityHidden(true)
                        }
                    }
                    .padding(16)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: receiver.active ? "waveform" : "photo")
                        .font(.system(size: 42, weight: .light)).foregroundStyle(.cyan)
                    Text(receiver.active ? "Waiting for a picture" : "Slow-scan TV")
                        .font(.title2.weight(.medium))
                    Text(receiver.active ? "The first lines will appear here." : "Choose an audio source and start decoding.")
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding()
            }
        }
    }

    private func toggleReception() {
        if receiver.active { receiver.stop(); return }
        if microphone { receiver.start(from: window); return }
        receiver.start(from: window) { input in
            guard let tap = SSTVDeskInput(session: session, receive: { samples, rate in
                SSTVAudioBlock(samples: samples, rate: Double(rate), stereo: true).send(to: input)
            }, ended: { input.finish() }) else { return nil }
            return { tap.stop() }
        }
    }

    private func savePicture() {
        guard let image = receiver.image, let mode = receiver.mode else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "SSTV \(mode.name).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url, options: .atomic)
        } catch { saveError = error.localizedDescription }
    }
}
