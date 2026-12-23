import SwiftUI

/// The session owns monitoring. Opening the editor or previewing coverage never starts an SDR.
struct ActivityMonitoringView: View {
    @Environment(\.receiverDeskLayout) private var layout
    @AppStorage(ActivityHistoryPolicy.preferenceKey) private var policy = ActivityHistoryPolicy.automatic
    @ObservedObject private var manager: ActivityMonitorManager
    @ObservedObject private var session: RadioSession
    private let request: BackgroundMonitorRequest?
    @State private var draft: ActivityMonitorPlan
    @State private var edited = false
    @State private var prompt: Prompt?
    @State private var error: String?
    @State private var target: MonitorTarget?
    @State private var pendingRequest: BackgroundMonitorRequest?
    @State private var showTuning = false
    @State private var showCaptures = false

    init(session: RadioSession, request: BackgroundMonitorRequest? = nil) {
        self.session = session
        self.request = request
        let manager = session.activityMonitors
        self.manager = manager
        _draft = State(initialValue: manager.unsavedPlan ?? manager.plans.first ?? Self.newPlan(session))
        _edited = State(initialValue: manager.unsavedPlan != nil)
    }

    private var studio: Bool { layout == .studio }
    private var saved: ActivityMonitorPlan? { manager.plans.first { $0.id == draft.id } }
    private var receiver: RadioDevice? { session.availableReceivers.first { $0.physicalIdentity == draft.receiverID } }

    private static func newPlan(_ session: RadioSession, receiverID: String? = nil) -> ActivityMonitorPlan {
        let assigned = Set(session.activityMonitors.plans.filter(\.enabled).map(\.receiverID))
        let available = session.availableReceivers.filter { !assigned.contains($0.physicalIdentity) }
        var plan = ActivityMonitorPlan()
        if let receiverID {
            plan.receiverID = receiverID
            plan.receiverName = session.availableReceivers.first { $0.physicalIdentity == receiverID }?.discoveryLabel ?? "Receiver"
        } else if let device = available.first(where: { $0.id != session.selectedDevice }) ?? available.first ?? session.availableReceivers.first {
            plan.receiverID = device.physicalIdentity
            plan.receiverName = device.discoveryLabel
        }
        return plan
    }

    private var plan: Binding<ActivityMonitorPlan> {
        Binding(get: { draft }, set: { value in
            draft = value
            manager.unsavedPlan = value
            edited = true
            error = nil
        })
    }

    private enum Prompt: Identifiable {
        case discard(ActivityMonitorPlan, imported: Bool), changeType, remove, failure(String)
        var id: Int {
            switch self { case .discard: 0; case .changeType: 1; case .remove: 2; case .failure: 3 }
        }
    }

    private func select(_ next: ActivityMonitorPlan, imported: Bool = false) {
        guard next.id != draft.id else { return }
        if edited { prompt = .discard(next, imported: imported) }
        else { load(next, imported: imported) }
    }

    private func follow(_ request: BackgroundMonitorRequest) {
        if let imported = request.draft {
            select(imported, imported: true)
        } else if let id = request.planID, let requested = manager.plans.first(where: { $0.id == id }) {
            select(requested)
        } else if let id = request.receiverID {
            let matches = manager.plans.filter { $0.receiverID == id }
            let current = matches.first { manager.running.contains($0.id) }
            if let requested = current ?? matches.first(where: \.enabled) ?? matches.first { select(requested) }
            else if draft.receiverID != id { select(Self.newPlan(session, receiverID: id)) }
        }
    }

    private func load(_ next: ActivityMonitorPlan, imported: Bool = false) {
        draft = next
        manager.unsavedPlan = imported ? next : nil
        edited = imported
        error = nil
        showTuning = false
    }

    private func changeType() {
        var updated = draft
        updated.channels = []
        updated.ranges = []
        updated.recordAudio = false
        updated.captures = nil
        updated.startedBy = nil
        updated.shortwaveHunting = nil
        updated.filterDCSpikes = nil
        updated.isBandDiscovery.toggle()
        plan.wrappedValue = updated
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            sidebar.frame(width: 218).studioInsetBackground(studio, opacity: 0.2)
            VStack(alignment: .leading, spacing: 11) {
                assignment
                frequencyList
                schedule
                Divider()
                actions
            }
        }
        .onChange(of: request, initial: true) { _, next in
            if target != nil || showCaptures { pendingRequest = next }
            else if let next { follow(next) }
        }
        .sheet(isPresented: $showCaptures, onDismiss: {
            if let pendingRequest { follow(pendingRequest) }
            pendingRequest = nil
        }) {
            MonitorCaptureEditor(plan: draft) { plan.wrappedValue = $0 }
        }
        .sheet(item: $target, onDismiss: {
            // The modal's range index belongs to the current draft. Never swap
            // plans underneath it if another workspace requests this window.
            if let pendingRequest { follow(pendingRequest) }
            pendingRequest = nil
        }) { entry in
            MonitorTargetEditor(entry: entry, plan: draft, session: session, device: receiver) { updated in
                plan.wrappedValue = updated
            }
        }
        .alert(item: $prompt) { request in
            switch request {
            case .discard(let next, let imported):
                Alert(title: Text("Discard unsaved changes?"), primaryButton: .destructive(Text("Discard")) { load(next, imported: imported) },
                      secondaryButton: .cancel())
            case .changeType:
                Alert(title: Text("Switch to \(draft.isBandDiscovery ? "Channels" : "Band Discovery")?"),
                      message: Text("Switching clears the frequencies in this draft and turns off automatic captures. The saved plan stays unchanged until you save."),
                      primaryButton: .destructive(Text("Switch and clear"), action: changeType), secondaryButton: .cancel())
            case .remove:
                Alert(title: Text("Remove this plan?"), message: Text("Monitoring will stop. History and saved audio will stay available."),
                      primaryButton: .destructive(Text("Remove")) {
                          manager.remove(draft.id)
                          load(manager.plans.first ?? Self.newPlan(session))
                      }, secondaryButton: .cancel())
            case .failure(let message):
                Alert(title: Text("Couldn’t update monitoring"), message: Text(message))
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Plans").font(.headline)
                Spacer()
                SkywaveHelpButton(.monitoring)
            }.padding([.horizontal, .top], 10)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(manager.plans) { item in
                            planRow(item).id(item.id)
                        }
                        if saved == nil {
                            Label("New plan", systemImage: "pencil").font(.headline).padding(9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                                .id(draft.id)
                        }
                    }.padding(.horizontal, 6)
                }.onChange(of: draft.id, initial: true) { _, id in proxy.scrollTo(id) }
            }
            VStack(alignment: .leading, spacing: 8) {
                if policy == .off {
                    Label("Plans pause while Activity History is off.", systemImage: "pause.circle").foregroundStyle(.orange)
                }
                if let issue = manager.patrolMigrationIssue {
                    Button("Review saved patrol", systemImage: "exclamationmark.triangle") {
                        prompt = .failure(issue)
                    }.help(issue).foregroundStyle(.orange)
                }
                if let issue = manager.notificationIssue {
                    Label(issue, systemImage: "bell.slash").foregroundStyle(.orange)
                }
                Text("Plans can share an SDR when their active times don’t overlap. Save overlapping plans paused.")
                if edited {
                    Label("Unsaved changes", systemImage: "pencil").foregroundStyle(.primary)
                }
            }
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .padding([.horizontal, .bottom], 12)
        }
    }

    private func planRow(_ item: ActivityMonitorPlan) -> some View {
        let selected = item.id == draft.id
        let status = manager.status[item.id] ?? (item.enabled ? "Waiting" : "Paused")
        let schedule = (item.onceStart == nil ? "" : "Once · ") + item.scheduleLabel
        let color: Color = manager.running.contains(item.id) ? .green : item.enabled ? .orange : .secondary
        return Button { select(item) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.headline).lineLimit(1)
                Text((item.isBandDiscovery ? "Band Discovery" : "Channels") +
                     (item.listenAlong == true ? " · Listen Along" : "")).font(.caption.weight(.medium))
                Text(item.receiverName).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                Text(schedule).font(.caption.monospacedDigit()).lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 5) {
                    Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(status).font(.callout.weight(.medium)).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(9).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(selected ? 0.15 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(item.name) · \(item.receiverName)\n\(schedule) · \(status)")
    }

    private var assignment: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                TextField("Plan name", text: plan.name).textFieldStyle(.roundedBorder)
                Picker("Receiver", selection: Binding(get: { draft.receiverID }, set: { id in
                    guard let device = session.availableReceivers.first(where: { $0.physicalIdentity == id }) else { return }
                    draft.receiverName = device.discoveryLabel
                    plan.receiverID.wrappedValue = id
                })) {
                    if receiver == nil {
                        Text(draft.receiverID.isEmpty ? "Choose an SDR" : "\(draft.receiverName) · Offline").tag(draft.receiverID)
                    }
                    ForEach(session.availableReceivers) { device in Text(device.discoveryLabel).tag(device.physicalIdentity) }
                }.frame(width: 295)
            }
            if let origin = draft.startedBy {
                Label("\(origin) preset · Check the mode and schedule. Free this SDR before the plan starts.", systemImage: "scope")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let device = receiver {
                let setup = session.discoveryFleet.receptionProfile(for: device, cached: nil).setup
                Label {
                    Text(setup.label).lineLimit(1).truncationMode(.middle)
                } icon: {
                    Image("YagiIcon").resizable().scaledToFit().frame(width: 16, height: 16)
                }
                .font(.callout).foregroundStyle(.secondary)
                .help("Uses the current Receiver Desk and Signal Discovery profile for this SDR.")
                if device.provisionalIdentity {
                    Text("Temporary USB identity. You may need to reselect this receiver after reconnecting.")
                        .font(.caption).foregroundStyle(.orange)
                }
            } else {
                Text(draft.receiverID.isEmpty ? "Connect an SDR in Receiver Setup to assign a plan." : "Waiting for the assigned receiver to reconnect.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Picker("Plan type", selection: Binding(get: { draft.isBandDiscovery }, set: { band in
                    guard band != draft.isBandDiscovery else { return }
                    if draft.ranges.isEmpty && draft.channels.isEmpty && !draft.recordAudio { changeType() }
                    else { prompt = .changeType }
                })) {
                    Text("Channels").tag(false)
                    Text("Band Discovery").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                .disabled(saved?.enabled == true)
                .help(saved?.enabled == true ? "Pause the plan to change its type." : "Choose how this SDR checks for activity.")
                if draft.isBandDiscovery {
                    Toggle("Filter DC spikes", isOn: Binding(get: { draft.detectsDCSpikes },
                        set: { plan.filterDCSpikes.wrappedValue = $0 }))
                        .fixedSize()
                        .help("Keep suspected spikes at the RF center out of detections, alerts and automatic captures. On a silent, automatically tuned hold, Skywave may shift the center once to check the peak.")
                }
                if draft.isBandDiscovery, draft.ranges.contains(where: { $0.mode == .shortwaveAM }) {
                    Toggle("Shortwave hunting", isOn: Binding(get: { draft.shortwaveHunting == true },
                        set: { plan.shortwaveHunting.wrappedValue = $0 }))
                        .help("Use Signal Discovery’s shortwave detector for Shortwave AM ranges.")
                } else {
                    Text(draft.isBandDiscovery
                         ? "Search for multiple signals in each range."
                         : "Check known frequencies one at a time.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var frequencyList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if draft.isBandDiscovery {
                    Text(draft.ranges.count == 1 ? "1 range" : "\(draft.ranges.count) ranges").font(.headline)
                    if !draft.ranges.isEmpty { tuningPreview }
                } else {
                    let count = (try? draft.stations.count) ?? 0
                    Text(count == 1 ? "1 channel" : "\(count) channels").font(.headline)
                }
                Spacer()
                if !draft.isBandDiscovery {
                    Button("Channel", systemImage: "plus") { target = MonitorTarget() }
                }
                Button("Range", systemImage: "plus") { target = MonitorTarget(isRange: true) }
                if draft.isBandDiscovery {
                    twoMeterPreset
                } else {
                    presets.fixedSize()
                }
                Button("Clear") {
                    draft.ranges = []
                    plan.channels.wrappedValue = []
                }.disabled(draft.ranges.isEmpty && draft.channels.isEmpty)
            }.controlSize(.small)
            Divider()
            if draft.channels.isEmpty && draft.ranges.isEmpty {
                Text(draft.isBandDiscovery
                     ? "Add a range or choose 2 meters. Skywave calculates the tuning automatically."
                     : "Add a channel or range, or choose a preset or pinned station.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(draft.ranges.enumerated()), id: \.offset) { index, range in
                            let entry = MonitorTarget(range, at: index)
                            let detail = draft.isBandDiscovery ? entry.visitLabel : "\(entry.step) kHz steps"
                            frequencyRow("\(entry.start)–\(entry.end) MHz", detail, entry) {
                                plan.ranges.wrappedValue.remove(at: index)
                            }
                        }
                        ForEach(Array(draft.channels.enumerated()), id: \.element.id) { index, channel in
                            frequencyRow(channel.frequencyLabel, channel.name, MonitorTarget(channel, at: index)) {
                                plan.channels.wrappedValue.remove(at: index)
                            }
                        }
                    }
                }
            }
        }
        .padding(10).studioInsetBackground(studio, opacity: 0.2)
    }

    @ViewBuilder private var tuningPreview: some View {
        let result = Result { try BackgroundBandSlice.slices(for: draft, session: session, device: receiver) }
        switch result {
        case .success(let slices):
            Button(slices.count == 1 ? "Preview 1 slice" : "Preview \(slices.count) slices",
                   systemImage: "waveform.path.ecg") { showTuning = true }
                .popover(isPresented: $showTuning) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Tuning preview").font(.headline)
                        Text(slices.count == 1 ? "Stays tuned while this range is scheduled." :
                                "Visit times exclude tuning. Local windows can shorten a visit.")
                            .foregroundStyle(.secondary)
                        Divider()
                        ScrollView {
                            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                                GridRow {
                                    Text("Coverage")
                                    Text("Receiver dial")
                                    Text("Mode")
                                    Text("Visit")
                                }.fontWeight(.medium)
                                ForEach(slices.indices, id: \.self) { index in
                                    let slice = slices[index]
                                    GridRow {
                                        Text(slice.range.label)
                                        Text(slice.station.frequencyLabel)
                                        Text(slice.station.mode.rawValue)
                                        if slices.count == 1 { Text("Hold") }
                                        else { Text("\(slice.dwell.formatted(.number.precision(.fractionLength(0...1)))) s") }
                                    }
                                }
                            }.monospacedDigit()
                        }.frame(maxHeight: 280).scrollBounceBehavior(.basedOnSize)
                    }.font(.callout).padding(16).fixedSize()
                }
        case .failure(let error):
            Label("Check ranges", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                .help(error.localizedDescription)
        }
    }

    private func frequencyRow(_ frequency: String, _ detail: String, _ entry: MonitorTarget,
                              remove: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Button { target = entry } label: {
                HStack(spacing: 10) {
                    Text(frequency).monospacedDigit().fixedSize()
                    Text(detail).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading).lineLimit(entry.customVisit ? 2 : 1)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Text(entry.mode.rawValue).foregroundStyle(.secondary).fixedSize()
                    Image(systemName: "pencil")
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help("Edit \(frequency) · \(detail)")
            Button("Remove \(frequency)", systemImage: "minus.circle", action: remove)
                .labelStyle(.iconOnly).buttonStyle(.borderless)
        }.font(.callout).lineLimit(1).padding(.vertical, 2)
    }

    private var twoMeterPreset: some View {
        let band = draft.isBandDiscovery
        let range = ActivityMonitorRange(lower: 144_000_000, upper: band ? 148_000_000 : 147_987_500,
                                         step: 12_500, mode: .amateurFM)
        return Button(band ? "2 meters · 144–148 MHz" : "2 meters · 144–148 MHz · 12.5 kHz steps") {
            var updated = draft
            updated.ranges.append(range)
            accept(updated)
        }.disabled(draft.ranges.contains(range))
    }

    private var presets: some View {
        Menu("Add from…") {
            twoMeterPreset
            ForEach([ActivityService.gmrs, .frs, .cb, .murs, .marine], id: \.self) { service in
                Button(service.rawValue) {
                    add(service.bands.flatMap(\.channels).map { channel in
                        PinnedStation(frequency: channel.frequency, mode: service.mode, name: "\(service.rawValue) · \(channel.title)")
                    })
                }
            }
            Divider()
            Menu("Pinned stations") {
                let pins = session.pinnedStations.filter { $0.mode != .adsb && $0.mode != .ais }
                Button("All audio channels") { add(pins) }.disabled(pins.isEmpty)
                Divider()
                ForEach(pins) { pin in
                    Button("\(pin.frequencyLabel) · \(pin.name)") { add([pin]) }
                }
            }
        }
    }

    private func add(_ channels: [PinnedStation]) {
        var updated = draft
        var ids = Set(updated.channels.map(\.id))
        updated.channels += channels.filter { ids.insert($0.id).inserted }
        accept(updated)
    }

    private func accept(_ updated: ActivityMonitorPlan) {
        do {
            _ = try updated.validatedStations(in: session, device: receiver)
            plan.wrappedValue = updated
        } catch { prompt = .failure(error.localizedDescription) }
    }

    private var schedule: some View {
        VStack(alignment: .leading, spacing: 9) {
            MonitorScheduleEditor(plan: plan)
            HStack {
                Text("Threshold")
                Slider(value: plan.threshold, in: 3...40, step: 1).accessibilityLabel("Detection threshold")
                Text("\(Int(draft.threshold)) dB").monospacedDigit().frame(width: 45)
                Text("Lower values detect weaker signals.").foregroundStyle(.secondary).font(.caption)
            }
            HStack(spacing: 12) {
                Picker("Playback", selection: Binding(get: { draft.listenAlong == true }, set: { plan.listenAlong.wrappedValue = $0 })) {
                    Text("Background").tag(false)
                    Text("Listen Along").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    .help("Listen Along plays through Receiver Desk while it’s open. Closing the Desk silences playback and leaves monitoring running.")
                SkywaveHelpButton(.monitorLive, compact: true)
                Button("Automatic Captures…", systemImage: "waveform.badge.plus") { showCaptures = true }
                    .controlSize(.small)
                let enabled = draft.recordAudio || draft.captures?.enabled == true
                Text(enabled ? "On" : "Off").font(.callout)
                    .foregroundStyle(enabled ? Color.accentColor : .secondary)
            }
            HStack(spacing: 14) {
                Toggle("Notify on activity", isOn: plan.notify)
                    .help("At most one notification per minute per receiver and one per channel every 15 minutes.")
                Toggle("Keep Mac awake", isOn: Binding(get: { draft.keepAwake == true }, set: { plan.keepAwake.wrappedValue = $0 }))
                    .help("Prevent idle sleep while this plan is monitoring. The display can sleep.")
                if draft.listenAlong == true {
                    Text("Audio follows the open Receiver Desk.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var issue: String? {
        if draft.receiverID.isEmpty { return "Choose a connected receiver." }
        if draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a plan name." }
        do { try draft.validateSchedule() }
        catch { return error.localizedDescription }
        if draft.channels.isEmpty && draft.ranges.isEmpty {
            return draft.isBandDiscovery ? "Add a frequency range." : "Add a channel or range."
        }
        return error
    }

    private var actions: some View {
        let problem = issue
        let conflict = manager.activationIssue(for: draft)
        let enabled = saved?.enabled == true
        return HStack {
            if saved != nil {
                Button("Remove plan", systemImage: "trash") { prompt = .remove }
                    .labelStyle(.iconOnly).help("Remove plan")
            }
            if let message = problem ?? conflict ?? (edited ? nil : manager.status[draft.id]) {
                Text(message).font(.callout).lineLimit(2).help(message)
                    .foregroundStyle(problem != nil || conflict != nil ? Color.orange : .secondary)
            }
            Spacer(minLength: 0)
            if edited || (saved == nil && !manager.plans.isEmpty) {
                Button("Cancel") { load(saved ?? manager.plans.first ?? Self.newPlan(session)) }
            }
            if enabled {
                Button("Pause", systemImage: "pause.fill") { setEnabled(false) }
                    .help("Disable this plan until you enable it again")
            }
            if saved == nil || edited {
                let title = enabled ? (conflict == nil ? "Save" : "Pause & save") : "Save paused"
                Button(title) { save(enabled: enabled && conflict == nil) }.disabled(problem != nil)
            }
            if !enabled {
                let action = draft.onceStart != nil ? "Enable once" : draft.startMinute == nil ? "Start" : "Enable daily"
                Button(edited || saved == nil ? "Save & \(action.lowercased())" : action) {
                    if edited || saved == nil { save(enabled: true) }
                    else { setEnabled(true) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(problem != nil || conflict != nil || policy == .off)
                .help(conflict ?? action)
            }
        }.frame(minHeight: 30)
    }

    private func setEnabled(_ enabled: Bool) {
        do {
            try manager.setEnabled(enabled, for: draft.id)
            draft.enabled = enabled
            if edited { manager.unsavedPlan = draft }
        } catch { prompt = .failure(error.localizedDescription) }
    }

    private func save(enabled: Bool) {
        var updated = draft
        updated.enabled = enabled
        updated.name = updated.name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try manager.save(updated)
            load(updated)
        } catch { self.error = error.localizedDescription }
    }
}

private struct MonitorScheduleEditor: View {
    @Binding var plan: ActivityMonitorPlan

    private enum Schedule: String, CaseIterable {
        case continuous = "Continuous", once = "Once", daily = "Daily"
    }

    private var kind: Binding<Schedule> {
        Binding(get: {
            plan.onceStart != nil ? .once : (plan.startMinute == nil ? .continuous : .daily)
        }, set: { value in
            var updated = plan
            updated.startMinute = nil
            updated.onceStart = nil
            updated.onceEnd = nil
            switch value {
            case .continuous: break
            case .daily:
                updated.startMinute = 18 * 60
                if updated.endMinute == updated.startMinute { updated.endMinute = 0 }
            case .once:
                let start = rounded(.now).addingTimeInterval(300)
                updated.onceStart = start
                updated.onceEnd = start.addingTimeInterval(3600)
            }
            plan = updated
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                Picker("Schedule", selection: kind) {
                    ForEach(Schedule.allCases, id: \.self) { value in Text(value.rawValue).tag(value) }
                }.pickerStyle(.segmented).fixedSize()
                TimelineView(.everyMinute) { context in
                    Text(preview(at: context.date))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let start = plan.onceStart, let end = plan.onceEnd {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) { onceFields(start: start, end: end) }.fixedSize()
                    VStack(alignment: .leading, spacing: 4) { onceFields(start: start, end: end) }
                }
            } else if let start = plan.startMinute {
                HStack(spacing: 12) {
                    DatePicker("Start", selection: minute(start) { plan.startMinute = $0 }, displayedComponents: .hourAndMinute)
                    DatePicker("End", selection: minute(plan.endMinute) { plan.endMinute = $0 }, displayedComponents: .hourAndMinute)
                    Text(start > plan.endMinute ? "Overnight · Local time" : "Local time")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .datePickerStyle(.field).fixedSize().environment(\.timeZone, .gmt)
            }
        }
    }

    private func preview(at now: Date) -> String {
        if let start = plan.onceStart, let end = plan.onceEnd, start >= end { return "Check the dates and times." }
        if plan.startMinute == plan.endMinute { return "Check the daily window." }
        if plan.expired(at: now) { return "Window ended · Choose new dates to run again." }
        if kind.wrappedValue == .continuous, !plan.isBandDiscovery || plan.ranges.isEmpty ||
            plan.ranges.contains(where: { $0.patrol?.scheduled != true }) {
            return "Runs whenever the SDR is free."
        }
        if let date = plan.nextStart(after: now) {
            if date <= now { return "Window open now · Local time" }
            return "Next window · " + date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        }
        return "No upcoming window"
    }

    @ViewBuilder private func onceFields(start: Date, end: Date) -> some View {
        DatePicker("Start", selection: Binding(get: { start }, set: { date in
            let newStart = rounded(date)
            var updated = plan
            updated.onceStart = newStart
            // Carry the duration forward when moving both dates into the future.
            if newStart >= end, end > start {
                updated.onceEnd = newStart.addingTimeInterval(end.timeIntervalSince(start))
            }
            plan = updated
        }), displayedComponents: [.date, .hourAndMinute]).datePickerStyle(.field)
        DatePicker("End", selection: Binding(get: { end }, set: { plan.onceEnd = rounded($0) }),
                   displayedComponents: [.date, .hourAndMinute]).datePickerStyle(.field)
        Text("Local time").font(.callout).foregroundStyle(.secondary)
    }

    private func rounded(_ date: Date) -> Date {
        Calendar.current.dateInterval(of: .minute, for: date)?.start ?? date
    }

    // Represent all 1,440 local wall times, even when editing on a DST transition day.
    private func minute(_ value: Int, set: @escaping (Int) -> Void) -> Binding<Date> {
        Binding(get: { Date(timeIntervalSinceReferenceDate: Double(value * 60)) },
                set: { set((Int($0.timeIntervalSinceReferenceDate / 60) % 1440 + 1440) % 1440) })
    }
}

private struct MonitorTarget: Identifiable {
    let id = UUID()
    var index: Int?
    var isRange: Bool
    var mode = ReceiverMode.amateurFM
    var name = ""
    var start = ""
    var end = ""
    var step = "12.5"
    var customVisit = false
    var patrol = PatrolBand(low: "", high: "")
    var minutes = "10"

    var visitLabel: String {
        guard customVisit else { return "Automatic" }
        let dial = patrol.listen.flatMap { $0.isEmpty ? nil : $0 + " MHz" } ?? "Auto dial"
        let window = patrol.scheduled ? " · \(patrol.from)–\(patrol.until)" : ""
        return "\(minutes) min · \(dial)" + window
    }

    init(isRange: Bool = false) { self.isRange = isRange }

    init(_ range: ActivityMonitorRange, at index: Int) {
        self.init(isRange: true)
        self.index = index
        mode = range.mode
        start = PinnedStation(frequency: range.lower, mode: mode, name: "").frequencyMHz
        end = PinnedStation(frequency: range.upper, mode: mode, name: "").frequencyMHz
        step = String(Double(range.step) / 1_000)
        if let patrol = range.patrol {
            customVisit = true
            self.patrol = patrol
            minutes = String(patrol.minutes)
        }
    }

    init(_ station: PinnedStation, at index: Int) {
        self.init()
        self.index = index
        mode = station.mode
        name = station.name
        start = station.frequencyMHz
    }

    private func hertz(_ value: String, scale: Double = 1_000_000) -> UInt32? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let number = Double(text), let hz = UInt32(exactly: (number * scale).rounded()), hz > 0 else { return nil }
        return hz
    }

    func applying(to source: ActivityMonitorPlan) throws -> ActivityMonitorPlan {
        var result = source
        guard let low = hertz(start) else { throw RadioError.message("Enter a frequency in MHz.") }
        if isRange {
            guard let high = hertz(end), high > low, PinnedStation.frequencyRange.contains(high) else {
                throw RadioError.message("Enter an end frequency above the start, up to 2,000 MHz.")
            }
            // Band Discovery uses the receiver's capture width. Keep the stored
            // step independent of the tuning calculation and hidden from the form.
            let interval: UInt32
            if source.isBandDiscovery { interval = 12_500 }
            else if let value = hertz(step, scale: 1_000), value <= high - low { interval = value }
            else {
                throw RadioError.message("Enter a positive step in kHz that fits within the range.")
            }
            var range = ActivityMonitorRange(lower: low, upper: high, step: interval, mode: mode)
            if source.isBandDiscovery, customVisit {
                var settings = patrol
                settings.low = PinnedStation(frequency: low, mode: mode, name: "").frequencyMHz
                settings.high = PinnedStation(frequency: high, mode: mode, name: "").frequencyMHz
                guard let duration = Int(minutes), (1...1440).contains(duration) else {
                    throw RadioError.message("Use 1 to 1,440 minutes per visit.")
                }
                settings.minutes = duration
                if let text = settings.listen?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    guard let dial = hertz(text), (low...high).contains(dial) else {
                        throw RadioError.message("Enter a dial inside this range or leave it blank for automatic tuning.")
                    }
                    settings.listen = PinnedStation(frequency: dial, mode: mode, name: "").frequencyMHz
                } else { settings.listen = nil }
                guard settings.validTime else {
                    throw RadioError.message("Use two different local times in 24-hour HH:mm format.")
                }
                range.patrol = settings
            }
            if let index { result.ranges[index] = range }
            else { result.ranges.append(range) }
            guard result.ranges.filter({ $0 == range }).count == 1 else {
                throw RadioError.message("This range is already in the plan.")
            }
        } else {
            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let channel = PinnedStation(frequency: low, mode: mode, name: title.isEmpty ? mode.rawValue : title)
            if let index { result.channels[index] = channel }
            else { result.channels.append(channel) }
            guard result.channels.filter({ $0.id == channel.id }).count == 1 else {
                throw RadioError.message("This channel is already in the plan.")
            }
        }
        return result
    }
}

private struct MonitorTargetEditor: View {
    @Environment(\.receiverDeskLayout) private var layout
    @Environment(\.dismiss) private var dismiss
    @State var entry: MonitorTarget
    let plan: ActivityMonitorPlan
    let session: RadioSession
    let device: RadioDevice?
    let accept: (ActivityMonitorPlan) -> Void

    private var modes: [ReceiverMode] {
        ReceiverMode.allCases.filter { $0 != .adsb && $0 != .ais && (!plan.isBandDiscovery || $0 != .hdRadio) }
    }

    private var result: Result<(updated: ActivityMonitorPlan, count: Int), Error> {
        Result {
            let updated = try entry.applying(to: plan)
            let stations = try updated.validatedStations(in: session, device: device)
            return (updated, stations.count)
        }
    }

    private var visitSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Toggle("Customize patrol visit", isOn: $entry.customVisit)
                SkywaveHelpButton(.patrol, compact: true)
            }
            if entry.customVisit {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                    GridRow {
                        Text("Minutes")
                        HStack {
                            TextField("1–1440", text: $entry.minutes)
                                .accessibilityLabel("Minutes per range")
                            Stepper("Minutes", value: Binding(get: { min(1440, max(1, Int(entry.minutes) ?? 1)) },
                                set: { entry.minutes = String($0) }), in: 1...1440).labelsHidden()
                        }
                    }
                    GridRow {
                        Text("Dial MHz")
                        TextField("Automatic", text: Binding(get: { entry.patrol.listen ?? "" },
                            set: { entry.patrol.listen = $0 })).accessibilityLabel("Optional fixed dial in MHz")
                    }
                }
                Text("Time is divided across slices with at least 8 seconds each. A fixed dial must capture the entire range.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle("Limit to a daily window", isOn: $entry.patrol.scheduled)
                if entry.patrol.scheduled {
                    HStack {
                        TextField("HH:mm", text: $entry.patrol.from).frame(width: 66).accessibilityLabel("From")
                        Text("to")
                        TextField("HH:mm", text: $entry.patrol.until).frame(width: 66).accessibilityLabel("Until")
                        Text("Local · 24-hour time").font(.callout).foregroundStyle(.secondary)
                    }
                    Text("This range runs only when both the window and the plan schedule are active.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    var body: some View {
        let check = result
        VStack(alignment: .leading, spacing: 14) {
            Text(entry.isRange ? "Frequency range" : "Individual channel").font(.title2.bold())
            if plan.isBandDiscovery {
                Text("Skywave holds a single slice. Larger plans rotate through slices every 8 seconds by default.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                GridRow {
                    Text("Mode")
                    Picker("Mode", selection: $entry.mode) {
                        ForEach(modes) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }.labelsHidden()
                }
                GridRow {
                    Text(entry.isRange ? "From MHz" : "Frequency MHz")
                    TextField("146.520", text: $entry.start).accessibilityLabel("Frequency in MHz")
                }
                if entry.isRange {
                    GridRow {
                        Text("To MHz")
                        TextField("147.000", text: $entry.end).accessibilityLabel("Upper frequency in MHz")
                    }
                    if !plan.isBandDiscovery {
                        GridRow {
                            Text("Step kHz")
                            TextField("12.5", text: $entry.step).accessibilityLabel("Step in kHz")
                        }
                    }
                } else {
                    GridRow {
                        Text("Name")
                        TextField("Optional", text: $entry.name).accessibilityLabel("Channel name")
                    }
                }
            }
            if plan.isBandDiscovery {
                Divider()
                visitSettings
            }
            Group {
                switch check {
                case .success(let preview):
                    if plan.isBandDiscovery {
                        Text(preview.count == 1 ? "Plan total · 1 slice" : "Plan total · \(preview.count) slices")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Plan total · \(preview.count) of 1,024 channels").foregroundStyle(.secondary)
                    }
                case .failure(let error):
                    Text(error.localizedDescription).foregroundStyle(.orange)
                }
            }.font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(entry.index == nil ? "Add" : "Apply") {
                    if case .success(let preview) = check { accept(preview.updated); dismiss() }
                }
                .keyboardShortcut(.defaultAction).disabled((try? check.get()) == nil)
            }
        }
        .frame(width: 365).padding(20).studioDetailCanvas(layout == .studio)
    }
}
