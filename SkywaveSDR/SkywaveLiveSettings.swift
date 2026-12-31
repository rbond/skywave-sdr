import SwiftUI

@MainActor struct SkywaveLiveSettings: View {
    @ObservedObject var live: SkywaveLiveController
    @ObservedObject private var session: RadioSession
    @State private var token = ""
    @State private var confirmRemoval = false
    @State private var credentialExpanded = false
    @State private var showStation = false

    init(live: SkywaveLiveController) {
        self.live = live
        session = live.session
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Label("Skywave Live", systemImage: "antenna.radiowaves.left.and.right")
                            .font(.title2.weight(.semibold))
                        Text(live.sharing ? "Sharing enabled · " + live.destination.host : "Sharing is off")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if live.sharing {
                        Button("Stop Sharing", role: .destructive) { live.stopAll() }
                            .buttonStyle(.borderedProminent).tint(.red)
                    }
                }
                HStack {
                    Picker("Relay", selection: Binding(get: { live.destination }, set: {
                        token = ""
                        live.changeDestination($0)
                        credentialExpanded = !live.hasToken
                    })) {
                        ForEach(LiveDestination.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .disabled(live.sharing)
                    Spacer(minLength: 8)
                    Link(destination: live.destination.dashboard) {
                        Label("Open Dashboard", systemImage: "arrow.up.right.square")
                    }
                }
                Text(live.destination == .local
                    ? "For accounts and station sharing, run npm run accounts -- --publisher in skywave_live. The local dashboard runs on port 3001."
                    : "Sends live data to " + live.destination.host + ". Use only with a provisioned relay and its own publisher token.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                credentialPanel
                if let error = live.error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                if !live.status.isEmpty {
                    HStack {
                        Label(live.viewerCount == 1 ? "1 connected tab" : "\(live.viewerCount) connected tabs", systemImage: "person.2")
                        Spacer()
                        Label(ByteCountFormatter.string(fromByteCount: Int64(live.uploadRate), countStyle: .decimal) + "/s",
                              systemImage: "arrow.up.circle")
                    }
                    .font(.callout.monospacedDigit())
                }
                ForEach(LiveSlot.allCases, id: \.self) { slot in
                    receiver(slot)
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("Station sharing", systemImage: "square.and.arrow.up").font(.headline)
                            Spacer()
                            Button("Manage…") { showStation = true }.disabled(!live.hasToken || !token.isEmpty)
                        }
                        Text("Share decoder observations, calendar hours, discoveries or individual recordings. Each needs your approval.")
                        if live.contributions.sharing {
                            Text(live.contributions.posting ? "Uploading a recording" : "\(live.contributions.status.count) station sources enabled")
                                .fontWeight(.medium).foregroundStyle(.tint)
                        }
                        if let message = live.contributions.message { Text(message) }
                    }.font(.callout).padding(6)
                }
                Text("Live sharing follows the selected receiver’s tuning, including changes made by paired devices. Silent monitors share spectrum only. Sleep or quit stops publishing. Uploaded files remain available until deleted or expired.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
        }
        .frame(minWidth: 520, idealWidth: 590, minHeight: 460)
        .studioToolWindow()
        .onAppear {
            live.refreshCredential()
            credentialExpanded = !live.hasToken
        }
        .onDisappear { token = "" }
        .sheet(isPresented: $showStation) { LiveStationSheet(live: live) }
    }

    private var credentialPanel: some View {
        DisclosureGroup(isExpanded: $credentialExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                SecureField("Publisher token for " + live.destination.host, text: $token)
                    .textFieldStyle(.roundedBorder).privacySensitive()
                    .disabled(live.sharing)
                HStack {
                    Button(live.hasToken ? "Replace Token" : "Save Token") {
                        live.saveToken(token)
                        token = ""
                        if live.error == nil { credentialExpanded = false }
                    }
                    .disabled(live.sharing || token.isEmpty)
                    if live.hasToken {
                        Button("Remove Token…", role: .destructive) { confirmRemoval = true }
                    }
                }
                Text("Use a separate token for each destination. Stop sharing to change it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.top, 6)
        } label: {
            Label(live.hasToken ? "Publisher token saved in Keychain" : "Save a publisher token in Keychain",
                  systemImage: live.hasToken ? "lock.fill" : "key")
        }
        .alert("Remove this publisher token?", isPresented: $confirmRemoval) {
            Button("Remove Token", role: .destructive) { token = ""; live.removeToken() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Sharing will stop. This removes the token from this Mac. To revoke it for all publishers, rotate it at the relay.")
        }
    }

    private func deviceTitle(_ device: RadioDevice, in devices: [RadioDevice]) -> String {
        let matches = devices.filter { $0.name == device.name }
        guard matches.count > 1, let index = matches.firstIndex(of: device) else { return device.name }
        return device.name + " · #" + String(index + 1)
    }

    private func receiver(_ slot: LiveSlot) -> some View {
        let choices = session.receiverDevices.filter { $0.family == slot.family }
        let selected = live.selected[slot]
        let current = choices.first { $0.physicalIdentity == selected?.physicalIdentity }
        let status = live.status[slot]
        let audio = live.audio.contains(slot)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(slot.title).font(.headline)
                Spacer()
                if let status {
                    Label(status.phase.label, systemImage: status.phase == .live ? "dot.radiowaves.left.and.right" : "circle")
                        .foregroundStyle(status.phase == .live ? Color.green : Color.secondary)
                        .font(.callout.weight(.medium))
                }
            }
            HStack {
                Picker(slot.title, selection: Binding(get: { selected?.physicalIdentity ?? "" }, set: { key in
                    live.select(choices.first { $0.physicalIdentity == key }, for: slot)
                })) {
                    Text(choices.isEmpty ? "No receiver available" : "Choose receiver").tag("")
                    if let selected, current == nil {
                        Text(selected.name + " · Offline").tag(selected.physicalIdentity)
                    }
                    ForEach(choices) { device in
                        Text(deviceTitle(device, in: choices)).tag(device.physicalIdentity)
                    }
                }
                .labelsHidden().disabled(choices.isEmpty || status != nil || live.contributions.using(slot))
                if status != nil {
                    Button("Stop") { live.stop(slot) }
                } else {
                    Button("Share Spectrum") { live.start(slot) }
                        .disabled(!live.hasToken || current == nil || !token.isEmpty)
                }
            }
            HStack {
                Toggle("Share live audio", isOn: Binding(get: { audio }, set: { live.shareAudio($0, for: slot) }))
                    .toggleStyle(.switch).controlSize(.small)
                    .disabled(!audio && (current == nil || status == nil || status?.phase == .rejected))
                Spacer()
                if audio, let status {
                    Text(status.audioCodec?.label ?? (status.meter == nil ? "Waiting for dial audio" : "Encoding audio"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if selected != nil {
                LivePublisherAudioControls(slot: slot, gain: Binding(
                    get: { live.publisherGain(for: slot).decibels },
                    set: { live.setPublisherGain($0, for: slot) }
                ), meter: audio ? status?.meter : nil)
            }
            if audio, let status,
               status.audioPackets > 0 || status.busyTicks > 0 || status.discardedDuration > 0 {
                let dropped = Int((status.discardedDuration * 1_000).rounded())
                Text("\(status.audioPackets) packets sent · \(dropped) ms discarded · \(status.busyTicks) busy writes")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .help(String(format: "This connection · %.2f s collected, %.2f s encoded, %.2f s transmitted. Busy writes defer audio until the next update. Discards count expired or excess audio on this Mac.",
                                 status.drainedDuration, status.encodedDuration, status.sentDuration))
            }
            if status?.phase == .rejected {
                Text("Stop sharing and check the token for this relay.").font(.caption).foregroundStyle(.orange)
            } else if status?.phase == .waiting {
                Text("Tune this receiver in Receiver Desk or run a monitoring plan.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct LivePublisherAudioControls: View {
    let slot: LiveSlot
    @Binding var gain: Double
    let meter: LivePublisherMeter?

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Text("Publisher Audio Gain").font(.callout.weight(.medium))
                Slider(value: $gain, in: LivePublisherGain.range, step: 1)
                    .controlSize(.small)
                    .accessibilityLabel("\(slot.title) publisher audio gain")
                    .accessibilityValue("\(Int(gain)) decibels")
                Text("\(Int(gain)) dB")
                    .font(.callout.monospacedDigit()).frame(width: 48, alignment: .trailing)
            }
            .help("Adjust only this receiver’s Skywave Live audio from −24 to 0 dB. Both channels share the same gain. Default is −6 dB.")
            if let meter {
                meters(meter)
            }
        }
    }

    private func meters(_ meter: LivePublisherMeter) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                Text(meter.right == nil ? "Mono mix · after gain, before clipping" : "Opus input · after gain, before clipping")
                Spacer()
                Text("Peak dBFS").frame(width: 62, alignment: .trailing)
                Text("2 s hold").frame(width: 54, alignment: .trailing)
            }
            .foregroundStyle(.secondary)
            if let right = meter.right {
                channel("L", meter.left)
                channel("R", right)
            } else {
                channel("Mono", meter.left)
            }
        }
        .font(.caption.monospacedDigit())
        .help("Sample peaks from −60 to 0 dBFS before limiting, resampling and encoding. Full scale means possible clipping. Clipped means the Mac limited a peak above 0 dBFS. Warnings last 3 seconds. Browser levels can differ after decoding.")
    }

    private func channel(_ label: String, _ level: LivePublisherMeter.Channel) -> some View {
        let warning = level.clipped ? "Clipped" : level.fullScale ? "Full scale" : ""
        return HStack(spacing: 8) {
            Text(label).fontWeight(.medium).frame(width: meter?.right == nil ? 32 : 12, alignment: .leading)
            GeometryReader { geometry in
                let width = geometry.size.width
                let fill = width * fraction(level.dbFS)
                let hold = width * fraction(level.heldDBFS)
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary).frame(height: 7)
                    LinearGradient(stops: [
                        .init(color: .green, location: 0.78), .init(color: .yellow, location: 0.9),
                        .init(color: .red, location: 1)
                    ], startPoint: .leading, endPoint: .trailing)
                    .frame(height: 7)
                    .mask(alignment: .leading) { Capsule().frame(width: fill) }
                    if hold > 0 {
                        Rectangle().fill(.primary).frame(width: 2, height: 11).offset(x: max(0, hold - 2))
                    }
                }
                .frame(height: 11)
            }
            .frame(height: 11)
            Text(warning)
                .foregroundStyle(level.clipped ? Color.red : .orange).bold()
                .frame(width: 60, alignment: .trailing)
            Text(readout(level.dbFS)).frame(width: 62, alignment: .trailing)
            Text(readout(level.heldDBFS)).foregroundStyle(.secondary).frame(width: 54, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) publisher peak")
        .accessibilityValue("\(readout(level.dbFS)) dBFS, hold \(readout(level.heldDBFS)) dBFS. \(warning)")
    }

    private func fraction(_ value: Float) -> CGFloat {
        CGFloat(min(1, max(0, (value + 60) / 60)))
    }

    private func readout(_ value: Float) -> String {
        guard value.isFinite else { return "−∞" }
        if value != 0, abs(value) < 0.05 { return value > 0 ? ">0" : "<0" }
        return String(format: value > 0 ? "+%.1f" : "%.1f", value)
    }
}

@MainActor struct LiveSharingBar: View {
    @ObservedObject var live: SkywaveLiveController
    var body: some View {
        if live.sharing {
            HStack(spacing: 12) {
                Label("Skywave Live", systemImage: "antenna.radiowaves.left.and.right").fontWeight(.semibold)
                Text(live.destination.host)
                Text(live.contributions.sharing ? "Station sharing" : live.status.values.contains(where: { $0.phase == .live }) ? "Live" : "Waiting")
                if live.status.keys.contains(where: { live.audio.contains($0) }) {
                    Label("Audio enabled", systemImage: "speaker.wave.2")
                }
                Spacer()
                Button("Stop Sharing", role: .destructive) { live.stopAll() }
            }
            .controlSize(.small).padding(.horizontal, 14).padding(.vertical, 7)
            .background(.bar)
        }
    }
}
