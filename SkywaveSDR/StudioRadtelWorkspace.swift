import AppKit
import SwiftUI

/// The selected control band, the handheld's active band and the cable's audio
/// source can all differ. Only the existing review sheet can apply a tune.
@MainActor struct StudioRadtelWorkspace: View {
    @ObservedObject var model: RadtelCableAudio
    @ObservedObject var session: FerriteRadioSession
    @ObservedObject var tuning: FerriteTuningModel
    let aprs: RadtelAPRS?
    let slot: Int
    @Binding var frequency: String
    @Binding var mode: FerriteReceiveMode?
    let inputError: String?
    let choose: (Int) -> Void
    let review: () -> Void
    let squelch: () -> Void
    let diagnostics: () -> Void
    @Environment(\.openWindow) private var openWindow
    @AppStorage(StudioDock.preferenceKey) private var dock = StudioDock.automatic
    @AppStorage(StudioPreference.controls) private var showsControls = true
    @AppStorage("radtelAPRSRadioID") private var mapRadioID = ""
    @State private var width: CGFloat = 0

    private var below: Bool { dock.isBelow(width: width) }
    private var usb: Bool { session.endpoint.kind == .usbSerial }
    private var radioName: String { model.hub.radio(for: session.endpoint.id)?.name ?? "Radtel" }
    private var band: String { ["A", "B", "C"][slot] }
    private var busy: Bool { tuning.busy || model.starting || model.stopping || session.phase != .live }

    var body: some View {
        let layout = below ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                           : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 12) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    bands(now: context.date)
                }
                if usb || model.active || model.saving {
                    StudioRadtelAudio(model: model, compact: below)
                } else {
                    bluetooth
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            if showsControls {
                inspector.frame(width: below ? nil : StudioMetrics.inspectorWidth)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private func bands(now: Date) -> some View {
        let fresh = session.phase == .live && session.state?.isFresh(at: now) == true
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(radioName).font(.title3.weight(.semibold)).lineLimit(1)
                Label(usb ? "USB Link" : "Bluetooth Link", systemImage: usb ? "cable.connector" : "antenna.radiowaves.left.and.right")
                    .font(StudioMetrics.caption).foregroundStyle(StudioDeskColors.highlight)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(StudioDeskColors.accent.opacity(0.12), in: Capsule())
                    .help("Change connections in Receiver Setup.")
                Spacer(minLength: 0)
                if let state = session.state {
                    let charge = state.batteryPercent
                    let level = min(100, ((charge + 12) / 25) * 25)
                    Label("\(charge)%", systemImage: "battery.\(level)percent")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(fresh && charge < 20 ? Color.orange : StudioDeskColors.secondary)
                        .help(String(format: "Last read %.2f V", Double(state.batteryMillivolts) / 1_000))
                }
                StudioIconButton("Receiver Setup", "gearshape") { openWindow(id: "receiver-setup") }
                StudioIconButton("Diagnostics", "stethoscope", action: diagnostics)
                StudioIconButton(showsControls ? "Hide Radio Controls" : "Show Radio Controls",
                                 below ? "rectangle.bottomthird.inset.filled" : "sidebar.right", active: showsControls) {
                    showsControls.toggle()
                }
            }
            if let state = session.state {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(state.slots) { value in
                        StudioRadtelBand(value: value, selected: value.id == slot, active: value.id == state.activeSlot,
                                         listening: model.source?.slot == value.id, fresh: fresh) {
                            if slot != value.id { choose(value.id) }
                            showsControls = true
                        }
                        .disabled(tuning.applying)
                    }
                }
                HStack {
                    Text("Band \(state.slots[state.activeSlot].label) \(fresh ? "active" : "last active")")
                    Spacer()
                    Text("MHz · \(fresh ? "Live state" : "Last read · Stale") · \(state.readAt.formatted(date: .omitted, time: .standard))")
                        .foregroundStyle(fresh ? StudioDeskColors.secondary : Color.orange)
                }.font(.caption.monospacedDigit()).foregroundStyle(StudioDeskColors.secondary)
            } else {
                Label("Waiting for radio state", systemImage: "clock").foregroundStyle(.secondary)
            }
        }.studioPanel()
    }

    private var inspector: some View {
        let horizontal = below && width >= 560
        let layout = horizontal ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                                : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                StudioSectionHeader(title: "Radio Controls", symbol: "slider.horizontal.3")
                Spacer()
                StudioDockMenu(below: below)
            }
            Divider()
            layout {
                controls.frame(maxWidth: .infinity, alignment: .topLeading)
                Divider()
                information.frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }.studioPanel()
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Band \(band)").font(.headline)
                Spacer()
                Text("Frequency · MHz").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 5) {
                step(-1)
                TextField("MHz", text: $frequency).textFieldStyle(.roundedBorder)
                    .font(.system(size: 16, weight: .medium, design: .rounded).monospacedDigit())
                    .multilineTextAlignment(.center)
                    .accessibilityLabel("Band \(band) frequency in MHz")
                    .onSubmit { if !busy { review() } }
                step(1)
            }
            Picker("Mode", selection: $mode) {
                if mode == nil { Text("Select mode…").tag(Optional<FerriteReceiveMode>.none) }
                ForEach(FerriteReceiveMode.allCases) { Text($0.label).tag(Optional($0)) }
            }
            HStack {
                Button("Squelch…", action: squelch)
                Button(action: review) {
                    Text(tuning.applying ? "Applying…" : tuning.busy ? "Reading…" : "Review Tune…")
                        .frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).tint(StudioDeskColors.accent)
            }.disabled(busy)
            if let message = inputError ?? tuning.result {
                Text(message).font(.caption).foregroundStyle(inputError == nil ? StudioDeskColors.secondary : Color.orange)
            }
            Text("Review changes to Band \(band)’s VFO. The radio chooses the audio source.")
                .font(.caption).foregroundStyle(StudioDeskColors.secondary)
        }.disabled(tuning.applying)
    }

    /// A step only edits the same local draft as the text field. Validate both
    /// ends of the step with the radio's existing 10 Hz input parser.
    private func step(_ direction: Int) -> some View {
        let next = mode.flatMap { mode -> FerriteTuneInput? in
            guard let input = try? FerriteTuneInput(slot: slot, mhz: frequency, mode: mode) else { return nil }
            let mhz = Double(Int(input.frequency10Hz) + direction * 500) / 100_000
            return try? FerriteTuneInput(slot: slot, mhz: String(format: "%.6f", mhz), mode: mode)
        }
        return StudioIconButton(direction > 0 ? "Increase draft by 5 kHz" : "Decrease draft by 5 kHz",
                                direction > 0 ? "plus" : "minus") {
            if let next { frequency = next.frequencyText }
        }.disabled(next == nil)
    }

    private var information: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Ferrite", systemImage: "radio").font(.headline)
            LabeledContent("Firmware", value: session.identity?.firmware ?? "Unknown")
            if let state = session.state {
                LabeledContent("Battery", value: String(format: "%d%% · %.2f V", state.batteryPercent, Double(state.batteryMillivolts) / 1_000))
                let gps = ["Off", "Searching", "Fix"][Int(state.gps)]
                LabeledContent("GPS", value: state.gps == 0 ? gps : "\(gps) · \(state.satellites) satellites")
            }
            Button("Open GNSS Lab", systemImage: "location") { openWindow(id: "gps-lab") }
                .help("Select Radtel \(usb ? "USB" : "Bluetooth") GPS in GNSS Lab.")
            Divider()
            if let aprs { StudioRadtelAPRS(receiver: aprs) }
            Button {
                mapRadioID = model.radioID.uuidString
                openWindow(id: "radtel-aprs")
            } label: {
                Label("Open Radtel APRS Map", systemImage: "map").frame(maxWidth: .infinity)
            }
        }.font(.callout)
    }

    private var bluetooth: some View {
        VStack(alignment: .leading, spacing: 14) {
            StudioSectionHeader(title: "Bluetooth Link", symbol: "antenna.radiowaves.left.and.right")
            LabeledContent("State and tuning", value: session.phase.rawValue)
            Divider()
            LabeledContent("Cable audio", value: "USB Link required")
            Text("Bluetooth Link carries radio data only. To listen or record, keep KISS off Cable and open USB Link in Receiver Setup.")
                .font(.callout).foregroundStyle(StudioDeskColors.secondary)
            Button("Receiver Setup", systemImage: "gearshape") { openWindow(id: "receiver-setup") }
        }.studioPanel(padding: 16)
    }
}

private struct StudioRadtelBand: View {
    let value: FerriteSlotState
    let selected: Bool
    let active: Bool
    let listening: Bool
    let fresh: Bool
    let select: () -> Void

    private var frequency: String {
        var text = String(format: "%.6f", Double(value.frequencyHz) / 1_000_000)
        while text.hasSuffix("0"), (text.split(separator: ".").last?.count ?? 0) > 3 { text.removeLast() }
        return text
    }
    private var flags: String {
        let states: [(UInt8, String)] = [(8, "Transmitting"), (128, "Off"), (16, "APRS held"),
            (2, "Scanning"), (4, "Squelch open"), (64, "Muted")]
        return states.compactMap { value.flags & $0.0 == 0 ? nil : $0.1 }.joined(separator: " · ")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: select) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text("Band \(value.label)").font(.callout.weight(.semibold))
                    Spacer(minLength: 0)
                    if listening { Image(systemName: "speaker.wave.2.fill").accessibilityLabel("Audio source") }
                    if active && fresh {
                        Circle().fill(Color.green).frame(width: 7, height: 7).accessibilityLabel("Active band")
                    }
                }
                Text(frequency).font(.system(size: 24, weight: .medium, design: .rounded).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.60)
                Text("\(value.source) · \(value.modeLabel)\(value.name.isEmpty ? "" : " · \(value.name)")")
                    .font(.caption).foregroundStyle(StudioDeskColors.secondary).lineLimit(1)
                if !flags.isEmpty || value.signalDBm != nil {
                    Text([flags, value.signalDBm.map { "\($0) dBm" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption2).foregroundStyle(value.flags & 8 != 0 ? Color.orange : StudioDeskColors.secondary)
                }
            }
            .foregroundStyle(selected ? StudioDeskColors.highlight : Color.primary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(10)
            .background(selected ? StudioDeskColors.accent.opacity(0.12) : Color.primary.opacity(0.045), in: shape)
            .overlay(shape.strokeBorder(selected ? StudioDeskColors.accent.opacity(0.60) : Color.clear))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("Select controls for Band \(value.label). Audio follows the radio.")
        .help("Select Band \(value.label) controls · \(frequency) MHz · \(value.source) \(value.name)")
    }
}

@MainActor private struct StudioRadtelAPRS: View {
    @ObservedObject var receiver: RadtelAPRS
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("APRS", systemImage: "dot.radiowaves.left.and.right").font(.headline)
                Spacer()
                if receiver.active {
                    Button("Stop") { receiver.stop() }.disabled(receiver.phase == .stopping)
                } else {
                    Text(receiver.phase.rawValue).foregroundStyle(.secondary)
                }
            }
            if receiver.active || receiver.phase == .attention {
                Text("\(receiver.transportLabel) KISS · \(receiver.status)").font(.caption)
            }
            if receiver.active || receiver.packetCount > 0 {
                let last = receiver.lastPacketAt.map { " · Last " + $0.formatted(date: .omitted, time: .standard) } ?? ""
                Text("\(receiver.packetCount) packets\(last)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
}
