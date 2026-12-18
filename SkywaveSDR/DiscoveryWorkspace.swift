import SwiftUI

struct DiscoveryWorkspace: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    let fleet: DiscoveryFleet
    enum ViewMode: String, CaseIterable {
        case receiver = "Receiver", all = "All receivers", saved = "Saved", report = "Combined report"

        func available(hasRadios: Bool, retainedSessions: Bool = false) -> Self {
            if !hasRadios && (self == .receiver || (self == .all && !retainedSessions)) { return .saved }
            return self
        }
    }
    @Environment(\.openWindow) private var openWindow
    @StateObject private var training = DiscoveryTrainingPresentation()
    @State private var morning = ""
    @State private var checking = false
    @State private var mode = ViewMode.receiver
    @State private var selected: String?
    @State private var page = SignalHuntView.Page.live

    var body: some View {
        let devices = fleet.receivers(in: session)
        let current = selected == nil ? session.listeningReceiver : devices.first { $0.physicalIdentity == selected }
        // The fleet also keeps disconnected radios with active timers so
        // All receivers can still end and save them. They cannot tune.
        let hasRadios = !session.receiverDevices.isEmpty
        let visible = mode.available(hasRadios: hasRadios, retainedSessions: !devices.isEmpty)
        VStack(spacing: 0) {
            HStack(spacing: studio ? 10 : 12) {
                if studio {
                    let count = session.receiverDevices.count
                    StudioToolHeading(title: "Signal Discovery", symbol: "scope",
                        subtitle: hasRadios ? "\(count) SDR\(count == 1 ? "" : "s") connected" : "No SDR connected")
                        .fixedSize(horizontal: true, vertical: false)
                }
                Picker("View", selection: Binding(get: { visible }, set: { next in
                    morning = ""
                    mode = next
                })) {
                    ForEach(ViewMode.allCases, id: \.self) { item in
                        if item.available(hasRadios: hasRadios, retainedSessions: !devices.isEmpty) == item {
                            Text(item.rawValue).tag(item)
                        }
                    }
                }.labelsHidden().pickerStyle(.segmented).controlSize(studio ? .small : .regular).fixedSize()
                Spacer(minLength: studio ? 0 : nil)
                if !hasRadios {
                    if !studio {
                        Label("No SDR connected", systemImage: "antenna.radiowaves.left.and.right.slash")
                            .foregroundStyle(.secondary)
                    }
                    Button(checking ? "Checking…" : "Check for SDRs", systemImage: "arrow.clockwise") {
                        checking = true
                    }.disabled(checking)
                    Button("Receiver Setup") { openWindow(id: "receiver-setup") }
                } else if visible == .receiver {
                    Picker("SDR", selection: $selected) {
                        Text("Follow Desk" + (session.listeningReceiver.map { " · " + $0.discoveryLabel } ?? "")).tag(nil as String?)
                        ForEach(devices, id: \.physicalIdentity) { device in
                            Text(device.discoveryLabel).tag(Optional(device.physicalIdentity))
                        }
                        if let selected, current == nil { Text("Disconnected").tag(Optional(selected)) }
                    }.frame(maxWidth: 340)
                    if let current, current.physicalIdentity != session.listeningReceiver?.physicalIdentity {
                        Button("Select in Desk") { _ = session.selectDeskReceiver(current.id) }
                            .disabled(session.scanning || session.phoneReceiverIssue(current) != nil || session.phoneOwns(current))
                            .help("Show this radio in Receiver Desk to tune it or run live Signal ID")
                    }
                }
            }
            .padding(.horizontal, 14).frame(height: studio ? 54 : 46)
            .background {
                if studio { StudioDeskColors.surface }
                else { Rectangle().fill(.quaternary.opacity(0.35)) }
            }
            Divider()
            switch visible {
            case .receiver:
                if let current {
                    SignalHuntView(session: session, hunt: fleet.hunt(for: current), page: $page)
                        .id(current.physicalIdentity)
                } else {
                    Text("The selected SDR is disconnected. Choose another in the SDR menu or review saved data below.")
                        .foregroundStyle(.secondary).padding(.top, 12)
                    saved
                }
            case .saved:
                saved
            case .all:
                DiscoveryReceiverList(session: session, fleet: fleet, devices: devices) { device, destination in
                    selected = device.physicalIdentity
                    page = destination
                    mode = .receiver
                }
            case .report:
                CombinedMorningView(session: session, fleet: fleet, morning: morning)
            }
        }.frame(minWidth: 900, minHeight: 600)
        // Hardware changes must not replace an in-progress review or pull
        // someone away from a saved view after a receiver reconnects.
        .onChange(of: visible, initial: true) { _, next in
            if next != mode { mode = next }
        }
        .task(id: checking) {
            guard checking else { return }
            defer { checking = false }
            session.refreshReceiverDiscovery()
            // The radio enumerates in the background. Receiver Desk may be closed.
            for _ in 0..<15 {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
                let found = session.radio.snapshot().devices
                if !found.isEmpty { session.updateReceiverSelection(found); return }
            }
        }
        .sheet(item: $training.request, onDismiss: { training.dismissed() }) { request in
            DiscoveryTrainingSheet(session: session, fleet: fleet, request: request)
        }
        .environmentObject(training)
        .environment(\.guidedTuning, GuidedTuning(session: session, fleet: fleet))
        .studioToolWindow()
    }

    private var saved: some View {
        SavedDiscoveryView(fleet: fleet) { date in
            morning = date
            mode = .report
        }
    }
}

private struct DiscoveryReceiverList: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    let fleet: DiscoveryFleet
    let devices: [RadioDevice]
    let open: (RadioDevice, SignalHuntView.Page) -> Void
    @State private var deadline = Calendar.current.nextDate(after: .now, matching: DateComponents(hour: 7, minute: 0),
        matchingPolicy: .nextTime) ?? Date().addingTimeInterval(28800)
    @State private var message = ""
    @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                if studio {
                    StudioToolHeading(title: "All receivers", symbol: "antenna.radiowaves.left.and.right",
                        subtitle: "Set a common end time or manage each receiver separately.")
                } else {
                    Label("All receivers", systemImage: "antenna.radiowaves.left.and.right").font(.title2.bold())
                }
                Spacer()
                SkywaveHelpButton(.receivers, status: helpStatus)
            }
            Text("Start listening on each SDR in Receiver Desk. Each radio keeps its own profile, watches and automatic saves when you switch receivers.")
                .foregroundStyle(.secondary)
            HStack {
                DatePicker("End time", selection: $deadline, displayedComponents: [.date, .hourAndMinute]).datePickerStyle(.field)
                Button("Start all eligible") {
                    let count = fleet.startAll(devices, in: session, deadline: deadline)
                    message = "Started \(count) timed session\(count == 1 ? "" : "s"). Existing timers are unchanged."
                }.buttonStyle(.borderedProminent).disabled(devices.isEmpty || deadline <= Date() || deadline.timeIntervalSinceNow > 86400)
                Button("Stop all discovery") { confirm = true }
                Spacer()
            }
            .studioToolPanel(studio)
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.secondary) }
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(devices, id: \.physicalIdentity) { device in
                        let hunt = fleet.hunt(for: device)
                        DiscoveryReceiverRow(session: session, device: device, hunt: hunt,
                            monitor: hunt.overnight, deadline: deadline) { open(device, $0) }
                    }
                }
            }.overlay {
                if devices.isEmpty { ContentUnavailableView("No SDRs available", systemImage: "antenna.radiowaves.left.and.right.slash") }
            }
            Text("Keep Receiver Desk open. Stopping discovery saves the reports and leaves playback running.")
                .foregroundStyle(.secondary).font(.callout)
        }.padding(18)
        .confirmationDialog("Stop discovery on every SDR and save all active reports?", isPresented: $confirm) {
            Button("Stop all discovery") { fleet.stopAll("Stopped together"); message = "Discovery stopped." }
        }
    }

    private var helpStatus: String {
        if devices.isEmpty { return "No SDRs available. You can still open Combined report and browse saved sessions." }
        if !(0...86400).contains(deadline.timeIntervalSinceNow) { return "Choose an end time in the next 24 hours." }
        let eligible = devices.filter {
            let hunt = fleet.hunt(for: $0)
            return !hunt.overnight.running && hunt.startIssue(in: session) == nil
        }
        return "\(eligible.count) of \(devices.count) receivers ready for a new timer. Existing timers keep their deadlines. Check the status under each receiver for restrictions."
    }
}

private struct DiscoveryReceiverRow: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    let device: RadioDevice
    @ObservedObject var hunt: SignalHunt
    @ObservedObject var monitor: OvernightMonitor
    let deadline: Date
    let open: (SignalHuntView.Page) -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let state = hunt.snapshot(session)
            let issue = hunt.startIssue(in: session)
            let profile = hunt.profile.resolved(state.mode, hunting: hunt.hunting)
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Circle().fill(monitor.running && !monitor.health.covered ? Color.orange :
                        hunt.enabled && hunt.detector.floor != nil ? Color.mint : .secondary).frame(width: 8, height: 8)
                    Text(device.discoveryLabel).font(.headline)
                        .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                    if hunt.isSelected(session) { Text("Receiver Desk").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    if monitor.running, let run = monitor.report {
                        Text(monitor.health.rawValue)
                        Text(OvernightSession.duration(run.deadline.timeIntervalSince(run.through))).monospacedDigit()
                    } else if hunt.enabled { Text("Live detection") }
                    Text("\(hunt.signals.count) live · \(hunt.watches.count) watched").foregroundStyle(.secondary)
                }
                Text(hunt.options.setup.label).font(.caption).foregroundStyle(.secondary)
                if state.receiving {
                    Text([SignalReference.hz(Double(state.tunedFrequency)), state.mode.rawValue, profile.rawValue,
                          hunt.range?.label].compactMap { $0 }.joined(separator: " · ")).monospacedDigit()
                }
                if let issue { Text(issue).foregroundStyle(.orange) }
                else if !monitor.issue.isEmpty { Text(monitor.issue).foregroundStyle(.orange) }
                if !hunt.issue.isEmpty { Text(hunt.issue).foregroundStyle(.orange) }
                if device.provisionalIdentity {
                    Text("Temporary USB identity. Watchlists may change after reconnecting.").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Live") { open(.live) }
                    Button("Explorer") { open(.explorer) }
                    Button("Watchlist") { open(.watch) }
                    Button(monitor.patrolEnabled ? "Overnight · Patrol" : "Overnight") { open(.overnight) }
                    Spacer()
                    if !monitor.running {
                        Toggle("Detect", isOn: $hunt.enabled).toggleStyle(.switch).controlSize(.small)
                        Button(monitor.patrolEnabled ? "Start patrol" : "Start timer") { monitor.start(session: session, hunt: hunt, deadline: deadline) }
                            .disabled(issue != nil || deadline <= Date() || deadline.timeIntervalSinceNow > 86400)
                    } else {
                        Button("End & save") { hunt.endOvernight(reason: "Ended manually") }
                    }
                }
            }.padding(14).discoverySurface(studio, classicOpacity: 0.45, radius: 10)
        }
    }
}

extension View {
    /// Keep the same content, padding and hit targets as the window changes appearance.
    func discoverySurface(_ studio: Bool, classicOpacity: Double, radius: CGFloat) -> some View {
        studioToolPanel(studio, padding: 0)
            .background {
                if !studio { RoundedRectangle(cornerRadius: radius).fill(.quaternary.opacity(classicOpacity)) }
            }
    }
}
