import SwiftUI

/// Automatic permission is reviewed here; changing a draft or opening this panel never sends.
@MainActor struct APRSISAutomaticBeaconPanel: View {
    @ObservedObject var automatic: APRSISAutomaticBeaconing
    @State private var expanded = false
    @State private var issue: String?

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                if automatic.armed {
                    APRSISAutomaticBeaconStatusView(automatic: automatic)
                } else {
                    DisclosureGroup("Configure automatic beaconing", isExpanded: $expanded) {
                        configuration.padding(.top, 8)
                    }
                    if automatic.tracking {
                        TimelineView(.periodic(from: .now, by: 1)) { timeline in
                            Text(automatic.fix?.summary(at: timeline.date) ?? "Waiting for a fresh GPS fix…")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text(automatic.status).font(.caption).foregroundStyle(.secondary)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        if let problem = automatic.readyProblem {
                            Text(problem).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let issue { Text(issue).font(.caption).foregroundStyle(.orange) }
                if let error = automatic.storageError { Text(error).font(.caption).foregroundStyle(.orange) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label("Automatic APRS-IS Beaconing", systemImage: "timer")
        }
        .sheet(item: Binding(get: { automatic.preview }, set: { if $0 == nil { automatic.cancelPreview() } })) { review in
            APRSISAutomaticBeaconReviewView(automatic: automatic, review: review)
        }
        .onDisappear {
            if !automatic.armed { automatic.stop("Automatic beacon editor closed. Position updates stopped.") }
        }
    }

    private var startGPSButton: some View {
        Button(automatic.tracking ? "Restart GPS Updates" : "Start GPS Updates", systemImage: "location") {
            issue = nil; automatic.startPositionUpdates()
        }.disabled(!automatic.canStartPositionUpdates)
    }
    private var stopGPSButton: some View {
        Button("Stop GPS Updates") { automatic.stop() }
    }

    private var configuration: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(automatic.stationSummary).font(.callout.weight(.semibold))
            Picker("Position", selection: $automatic.draft.source) {
                ForEach(APRSISAutomaticBeaconDraft.Source.allCases) { Text($0.label).tag($0) }
            }.pickerStyle(.menu)
            if automatic.draft.source == .fixed {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Fixed latitude · decimal degrees").font(.caption).foregroundStyle(.secondary)
                    TextField("Fixed latitude · decimal degrees", text: $automatic.draft.latitude)
                        #if os(iOS)
                        .keyboardType(.numbersAndPunctuation)
                        #endif
                        .accessibilityLabel("Automatic beacon fixed latitude")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Fixed longitude · decimal degrees").font(.caption).foregroundStyle(.secondary)
                    TextField("Fixed longitude · decimal degrees", text: $automatic.draft.longitude)
                        #if os(iOS)
                        .keyboardType(.numbersAndPunctuation)
                        #endif
                        .accessibilityLabel("Automatic beacon fixed longitude")
                }
                Text("This repeats the entered fixed position. It does not follow this device.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        startGPSButton
                        if automatic.tracking { stopGPSButton }
                    }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 8) {
                        startGPSButton
                        if automatic.tracking { stopGPSButton }
                    }
                }
                Text("Request current device GPS explicitly. Automatic sends pause if the fix is older than 30 seconds or less accurate than 100 m.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Timing", selection: $automatic.draft.timing) {
                ForEach(APRSISAutomaticBeaconDraft.Timing.allCases) { timing in
                    Text(timing.label).tag(timing)
                        .disabled(timing == .movement && automatic.draft.source != .device)
                }
            }.pickerStyle(.menu)
            if automatic.draft.timing == .interval {
                Picker("Beacon interval", selection: $automatic.draft.intervalMinutes) {
                    ForEach([1, 2, 5, 10, 15, 30, 60], id: \.self) { Text("\($0) min").tag($0) }
                }.pickerStyle(.menu)
            } else {
                Text("While moving: 2–30 minutes adjusted for speed. Stationary: 30 minutes. A 45° turn after at least 100 m can trigger a beacon. At least 60 seconds between automatic submissions.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Session length", selection: $automatic.draft.sessionMinutes) {
                Text("15 minutes").tag(15); Text("30 minutes").tag(30)
                Text("1 hour").tag(60); Text("2 hours").tag(120)
            }.pickerStyle(.menu)
            APRSISTransmitSymbolButton(symbol: $automatic.draft.symbol)
            TextField("Beacon comment (optional)", text: $automatic.draft.comment, axis: .vertical)
                .lineLimit(1...3)
            Text("\(automatic.draft.comment.utf8.count)/43 printable ASCII characters")
                .font(.caption).foregroundStyle(automatic.draft.comment.utf8.count > 43 ? Color.orange : .secondary)
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    Button("Review Automatic Session…", systemImage: "doc.text.magnifyingglass") {
                        do { _ = try automatic.prepareReview(); issue = nil }
                        catch { issue = error.localizedDescription }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(automatic.reviewProblem != nil)
                    if let problem = automatic.reviewProblem { Text(problem).font(.caption).foregroundStyle(.secondary) }
                }
            }
            Text("Review and Start authorize this bounded Internet session. Leaving the APRS-IS screen, losing the connection or access, stopping, or reaching the end time ends the session. On iPhone, leaving the foreground also stops it. Nothing resumes automatically.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .textFieldStyle(.roundedBorder)
        .onChange(of: automatic.draft.source) { _, source in
            if source == .fixed, automatic.draft.timing == .movement { automatic.draft.timing = .interval }
        }
    }
}

/// Keep the explicit Stop action visible when the user browses the map or other activity tabs.
@MainActor struct APRSISAutomaticBeaconStatusView: View {
    @ObservedObject var automatic: APRSISAutomaticBeaconing
    var body: some View {
        if automatic.armed {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                VStack(alignment: .leading, spacing: 5) {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            Label("Automatic APRS-IS · \(automatic.submitted) submitted", systemImage: "timer")
                            Spacer(minLength: 8)
                            stopButton
                        }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 5) {
                            Label("Automatic APRS-IS · \(automatic.submitted) submitted", systemImage: "timer")
                            stopButton
                        }
                    }
                    if automatic.sending { Text("Submitting one current beacon…").font(.caption) }
                    else if automatic.draft.timing == .movement {
                        Text("Next send: fresh movement, turn or stationary interval")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if let next = automatic.nextBeaconAt {
                        let seconds = max(0, Int(ceil(next.timeIntervalSince(timeline.date))))
                        Text(seconds == 0 ? "Next send: waiting for a valid position and ready connection" : "Next beacon in \(seconds / 60)m \(seconds % 60)s")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if let end = automatic.sessionEndsAt {
                        Text("Session ends \(end.formatted(date: .omitted, time: .shortened)) · \(automatic.draft.source.label)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text(automatic.status).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
        } else if automatic.tracking {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                VStack(alignment: .leading, spacing: 5) {
                    Label("GPS updates active · Automatic beaconing off", systemImage: "location")
                        .font(.callout.weight(.semibold))
                    Text(automatic.fix?.summary(at: timeline.date) ?? "Waiting for a fresh GPS fix…")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Stop GPS Updates", systemImage: "stop.fill") { automatic.stop() }
                        .buttonStyle(.bordered)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    private var stopButton: some View {
        Button("Stop Automatic Beaconing", systemImage: "stop.fill", role: .destructive) { automatic.stop() }
            .buttonStyle(.bordered).labelStyle(.titleAndIcon)
    }
}

@MainActor struct APRSISAutomaticBeaconReviewView: View {
    @ObservedObject var automatic: APRSISAutomaticBeaconing
    let review: APRSISAutomaticBeaconing.Review
    @Environment(\.dismiss) private var dismiss
    @State private var confirmed = false
    @State private var issue: String?
    var body: some View {
        NavigationStack {
            Form {
                Section("Review public automatic session") {
                    Label("APRS-IS · \(review.context.callsign)", systemImage: "globe.americas")
                        .font(.headline)
                    Text(review.draft.source.label)
                    Text("\(review.sample.latitudeText), \(review.sample.longitudeText)")
                        .font(.body.monospaced()).textSelection(.enabled)
                    APRSISTransmitSymbolSummary(symbol: review.draft.symbol)
                    if !review.draft.comment.isEmpty { Text(review.draft.comment).textSelection(.enabled) }
                    Text("\(review.draft.timingSummary) · \(review.draft.sessionMinutes) minute session")
                    Text(review.draft.source == .fixed
                        ? "The entered fixed position repeats until you stop or the session ends."
                        : "Future fresh GPS positions from this device will be public during this session.")
                        .font(.callout)
                    Text("Example packet: \(review.packet.tnc2)").font(.caption.monospaced())
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                Section {
                    Toggle("I authorize these automatic APRS-IS beacons for this session", isOn: $confirmed)
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(review.sample.summary(at: timeline.date)).font(.caption).foregroundStyle(.secondary)
                            if let problem = automatic.reviewProblem(review) {
                                Text(problem).font(.caption).foregroundStyle(.orange)
                            }
                            Button("Start Automatic Beaconing", systemImage: "play.fill") {
                                do { try automatic.start(review, confirmed: confirmed); dismiss() }
                                catch { issue = error.localizedDescription }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!confirmed || automatic.reviewProblem(review) != nil)
                        }
                    }
                    if let issue { Text(issue).font(.caption).foregroundStyle(.orange) }
                    Text("No automatic restart after backgrounding, disconnect, sleep or relaunch. Stop is available on the APRS-IS screen; submitted positions cannot be recalled.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .studioDetailPage("Review Automatic Beaconing", symbol: "location", subtitle: "APRS-IS · Internet position reports")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { automatic.cancelPreview(); dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 500, idealWidth: 560, minHeight: 620, idealHeight: 740)
        #endif
    }
}
