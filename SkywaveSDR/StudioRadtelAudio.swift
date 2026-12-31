import AppKit
import SwiftUI

/// Monitor the decoded cable stream. All recording, transport and source
/// transitions stay in RadtelCableAudio, including while the inspector moves.
@MainActor struct StudioRadtelAudio: View {
    @ObservedObject var model: RadtelCableAudio
    let compact: Bool
    @State private var details = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                StudioSectionHeader(title: "Audio spectrum", symbol: "waveform")
                Spacer()
                Text("USB · 12 kHz mono").font(.caption).foregroundStyle(StudioDeskColors.secondary)
                StudioIconButton("Audio details", "info.circle", active: details) { details.toggle() }
            }
            scope
            HStack {
                StudioStatus(label: sourceLabel, color: sourceColor)
                Spacer(minLength: 4)
                Text("Audio only · No RF I/Q").font(.caption).foregroundStyle(StudioDeskColors.secondary)
            }
            Divider()
            transport
            if model.problem {
                Text(model.status).font(.callout).foregroundStyle(.orange)
            } else if !model.active, let blocker = model.blocker {
                Text(blocker).font(.caption).foregroundStyle(StudioDeskColors.secondary)
            } else if model.active && model.source == nil {
                Text(model.status).font(.caption).foregroundStyle(StudioDeskColors.secondary)
            }
            if let message = model.recordingStatus {
                HStack {
                    Text(message).font(.caption).foregroundStyle(StudioDeskColors.secondary)
                    if let folder = model.savedFolder {
                        Button("Show Recording") { NSWorkspace.shared.open(folder) }.controlSize(.small)
                    }
                }
            }
            if details { audioDetails }
        }
        .studioPanel()
    }

    private var scope: some View {
        VStack(spacing: 0) {
            SpectrumView(bins: model.spectrum, tuningPosition: 0)
                .frame(height: compact ? 70 : 100)
                .accessibilityLabel("Received audio spectrum, zero to six kilohertz")
                .accessibilityValue(model.spectrum.isEmpty ? "No current audio" : "Live audio")
            HStack {
                Text("0")
                Spacer()
                Text("2")
                Spacer()
                Text("4")
                Spacer()
                Text("6 kHz")
            }
            .font(.caption.monospacedDigit()).padding(.horizontal, 9).frame(height: 22)
            WaterfallView(rows: model.rows, historyDepth: 100)
                .frame(height: compact ? 56 : 92)
                .accessibilityLabel("Received audio waterfall")
                .accessibilityValue(model.rows.isEmpty ? "No audio history" : "Audio history, newest at top")
            HStack {
                Text("Audio waterfall")
                Spacer()
                Text("Relative dBFS")
            }.font(.caption).padding(.horizontal, 9).frame(height: 24)
        }
        .foregroundStyle(.white.opacity(0.80))
        .background(StudioDeskColors.scope)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            if model.spectrum.isEmpty {
                Text(model.active ? "Waiting for audio" : "Audio stopped")
                    .font(.callout.weight(.medium)).foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.black.opacity(0.75), in: Capsule())
            }
        }
    }

    private var sourceLabel: String {
        if model.stopping { return "Stopping audio" }
        if model.starting { return "Starting audio" }
        if let source = model.source { return "Listening · \(source.label)" }
        return model.active ? "Waiting for audio" : "Stopped"
    }
    private var sourceColor: Color {
        if model.problem || model.stopping { return .orange }
        return model.source == nil ? .secondary : .green
    }

    private var transport: some View {
        HStack(spacing: 8) {
            Button {
                if model.active { model.stop() } else { model.start() }
            } label: {
                Label(model.stopping ? "Stopping…" : model.active ? "Stop Audio" : "Start Audio",
                      systemImage: model.active ? "stop.fill" : "play.fill")
            }
            .disabled(model.stopping || (!model.active && (model.saving || model.blocker != nil)))
            Button {
                if model.recording { model.stopRecording() } else { model.startRecording() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: model.recording ? "stop.circle.fill" : "circle.fill")
                        .font(.caption).foregroundStyle(.red)
                    Text(model.recording ? "Stop & Save" : model.saving ? "Saving…" : "Record")
                }
            }
            .disabled(model.saving || (!model.recording && (!model.active || model.starting || model.stopping)))
            .help("Record incoming samples before Mac volume, mute and EQ. Source changes, gaps and quiet periods start new WAV parts.")
            StudioIconButton("Open Recordings", "folder") { NSWorkspace.shared.open(model.recordingsFolder) }
                .disabled(!FileManager.default.fileExists(atPath: model.recordingsFolder.path))
            Spacer(minLength: 0)
            StudioIconButton(model.muted ? "Unmute Mac playback" : "Mute Mac playback",
                             model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", active: model.muted) {
                model.muted.toggle()
            }
            Slider(value: $model.volume, in: 0...1) { Text("Mac volume") }
                .labelsHidden().frame(minWidth: 64, maxWidth: 150)
                .help("Mac playback only. The radio speaker and recordings are unaffected.")
            Text("\(Int((model.volume * 100).rounded()))%")
                .font(.caption.monospacedDigit()).frame(width: 34, alignment: .trailing)
                .foregroundStyle(StudioDeskColors.secondary)
            PlaybackEqualizerButton(equalizer: model.playbackEqualizer, sampleRate: 12_000)
        }
    }

    private var audioDetails: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            if let source = model.source, let frequency = source.frequencyHz {
                let mhz = String(format: "%.6f", Double(frequency) / 1_000_000)
                Text("Last read · \(source.label) · \(mhz) MHz · \(source.mode ?? "Mode unknown")")
            }
            Text("\(model.blocks) blocks · \(model.missingSequences) missing · \(model.rejectedSequences) duplicate or out of order")
            Text("USB Link delivers 12 kHz mono µ-law audio. Each change of source or tuning and each gap clears the plots. Newest samples appear at the top.")
            Text("Mac mute, volume and EQ leave recordings unchanged. Bluetooth and iPhone relay do not carry this audio.")
        }.font(.caption.monospacedDigit()).foregroundStyle(StudioDeskColors.secondary)
    }
}
