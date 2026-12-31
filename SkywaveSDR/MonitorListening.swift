import SwiftUI

/// Listen Along is an output on the reserved monitor engine. It never claims a
/// Desk playback route, so an unrelated receiver or phone can keep listening.
@MainActor final class MonitorListening: ObservableObject {
    struct Levels {
        var volume: Double
        var muted: Bool
    }

    struct Output {
        let id = UUID()
        let planID: UUID
        let engine: any ScanRadio
        var levels: Levels

        func apply(deskOpen: Bool) {
            engine.setAudio(volume: Float(levels.volume), muted: !deskOpen || levels.muted)
        }
    }

    @Published private(set) var outputs: [String: Output] = [:]
    @Published private(set) var deskOpen = false
    // Keep the listener's mute and volume across a reconnect or a schedule
    // boundary. Do not write them into the user's regular Desk controls.
    private var adjustments: [UUID: Levels] = [:]

    func setDeskOpen(_ open: Bool) {
        guard open != deskOpen else { return }
        deskOpen = open
        for output in outputs.values { output.apply(deskOpen: open) }
    }

    func connect(_ plan: ActivityMonitorPlan, engine: any ScanRadio, initial: Levels) {
        let output = Output(planID: plan.id, engine: engine, levels: adjustments[plan.id] ?? initial)
        output.apply(deskOpen: deskOpen)
        outputs[plan.owner] = output
    }

    func adjust(_ owner: String, id: UUID, volume: Double? = nil, muted: Bool? = nil) {
        // An old slider event may arrive after the worker has handed off the SDR.
        guard var output = outputs[owner], output.id == id else { return }
        if let volume, volume.isFinite { output.levels.volume = max(0, min(1, volume)) }
        if let muted { output.levels.muted = muted }
        output.apply(deskOpen: deskOpen)
        adjustments[output.planID] = output.levels
        outputs[owner] = output
    }

    func disconnect(_ plan: ActivityMonitorPlan) {
        guard let output = outputs[plan.owner], output.planID == plan.id else { return }
        output.engine.setAudio(volume: 0, muted: true)
        output.engine.setScanMuted(true)
        output.engine.setMonitoringAudio(false)
        outputs[plan.owner] = nil
    }
}

extension RadioSession {
    func configureMonitorAudio(_ plan: ActivityMonitorPlan, engine: any ScanRadio, device: RadioDevice) {
        let listen = plan.listenAlong == true
        engine.setMonitoringAudio(listen)
        engine.setScanMuted(!listen)
        guard listen else { return }
        engine.setPlaybackEqualizer(playbackEqualizer(for: device).controls)
        let parked = deskSession(for: device)
        let current = listeningReceiver?.physicalIdentity == device.physicalIdentity
        let initial = MonitorListening.Levels(volume: parked?.volume ?? (current ? volume : 0.25),
                                             muted: parked?.muted ?? (current && muted))
        monitorListening.connect(plan, engine: engine, initial: initial)
    }

    func silenceMonitorAudio(_ plan: ActivityMonitorPlan) {
        monitorListening.disconnect(plan)
    }

    func takeMonitorDeskRequest(_ id: UUID) -> RadioDevice? {
        guard monitorDeskRequest == id else { return nil }
        monitorDeskRequest = nil
        return externalReceiverReservations.first { $0.id == id && $0.independentMonitor }?.device
    }
}

/// Live and Receiver Desk share one set of controls for each audible plan.
struct MonitorListeningControls: View {
    let session: RadioSession
    let owner: String
    let inDesk: Bool
    @ObservedObject private var listening: MonitorListening
    @Environment(\.openWindow) private var openWindow

    init(session: RadioSession, owner: String, inDesk: Bool = false) {
        self.session = session
        self.owner = owner
        self.inDesk = inDesk
        listening = session.monitorListening
    }

    var body: some View {
        if let output = listening.outputs[owner] {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 9) {
                    Label("Listen Along", systemImage: "headphones")
                        .font(.callout.weight(.medium)).fixedSize()
                        .help("Hear the plan’s current dial while Receiver Desk is open. Monitoring controls the tuning.")
                    Toggle("Mute", systemImage: output.levels.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                           isOn: Binding(get: { output.levels.muted }, set: {
                        listening.adjust(owner, id: output.id, muted: $0)
                    }))
                    .toggleStyle(.button).labelsHidden()
                    .help(output.levels.muted ? "Unmute this plan" : "Mute this plan")
                    Slider(value: Binding(get: { output.levels.volume }, set: {
                        listening.adjust(owner, id: output.id, volume: $0)
                    }), in: 0...1)
                    .accessibilityLabel("Listen Along volume for " + owner)
                    .frame(minWidth: 60, maxWidth: 156)
                    Text(output.levels.volume.formatted(.percent.precision(.fractionLength(0))))
                        .font(.callout.monospacedDigit()).frame(width: 42, alignment: .trailing)
                    if let device = session.externalReservation(for: owner)?.device {
                        PlaybackEqualizerButton(equalizer: session.playbackEqualizer(for: device))
                    }
                    if !inDesk {
                        Button("View in Desk", systemImage: "radio") {
                            guard let lease = session.externalReservation(for: owner), lease.independentMonitor,
                                  listening.outputs[owner]?.id == output.id else { return }
                            session.monitorDeskRequest = lease.id
                            openWindow(id: "receiver")
                        }.fixedSize()
                    }
                }.controlSize(.small)
                if !listening.deskOpen {
                    Text("Open Receiver Desk to hear this plan. Monitoring continues while it’s closed.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        if let issue = output.engine.snapshot().monitorPlaybackIssue {
                            Label("Audio unavailable · " + issue, systemImage: "speaker.slash")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
            }
        }
    }
}
