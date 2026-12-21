import SwiftUI

/// A compact panel inside existing Beacon pages, never a Receiver Desk layout.
@MainActor struct APRSBeaconNavigationView: View {
    @ObservedObject var navigation: APRSBeaconNavigation
    @Binding var latitude: String
    @Binding var longitude: String
    let review: () -> Void
    var body: some View {
        GroupBox("Position Source & Movement") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Position source", selection: Binding(get: { navigation.source }, set: { navigation.select($0) })) {
                    ForEach(APRSPositionSource.allCases) { source in
                        Text(source.rawValue).tag(source).disabled(source == .radio && navigation.radioProvider == nil)
                    }
                }.disabled(navigation.sending)
                if navigation.source == .manual {
                    Text("Uses the coordinates entered below. Saved/manual coordinates are not a live GPS fix. Movement-aware beaconing requires a live source.").font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack {
                        Button(navigation.tracking ? "Restart Position Updates" : "Start Position Updates") {
                            if navigation.deviceProvider == nil { navigation.deviceProvider = APRSDevicePosition() }
                            navigation.startTracking()
                        }.disabled(navigation.sending || (navigation.source == .radio && navigation.radioProvider == nil))
                        if navigation.tracking { Button("Stop Position Updates") { navigation.stop() } }
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        if let fix = navigation.fix {
                            Text(fix.summary(at: timeline.date)).font(.caption).monospacedDigit()
                            if let problem = navigation.positionProblem(movement: true) { Text("Movement: \(problem)").font(.caption).foregroundStyle(.orange) }
                        } else { Text("No position from the selected source.").font(.caption).foregroundStyle(.orange) }
                    }
                    Text("GPS updates supply the coordinates below. Editing coordinates selects Manual / saved and stops movement beaconing.").font(.caption).foregroundStyle(.secondary)
                }
                if navigation.radioProvider == nil { Text(navigation.radioUnavailable).font(.caption).foregroundStyle(.secondary) }
                DisclosureGroup("Movement policy") {
                    Text("While moving: 2–30 minutes, adjusted for speed. Stationary: 30 minutes. A turn of 45° after at least 100 m can trigger a beacon. Accuracy-sized movement is ignored. At least 60 seconds between automatic submissions.")
                        .font(.caption).foregroundStyle(.secondary)
                    Picker("Session length", selection: $navigation.policy.sessionMinutes) {
                        Text("15 minutes").tag(Optional(15)); Text("30 minutes").tag(Optional(30))
                        Text("1 hour").tag(Optional(60)); Text("2 hours").tag(Optional(120))
                        Text("Indefinite (until stopped)").tag(Int?.none)
                    }.disabled(navigation.armed)
                }
                if navigation.armed {
                    Button("Stop Movement Beaconing", role: .destructive) { navigation.disarm() }
                    if let end = navigation.sessionEndsAt { Text("Armed until \(end.formatted(date: .omitted, time: .standard)) · \(navigation.submitted) submitted").font(.caption) }
                    else { Text("Armed until stopped · \(navigation.submitted) submitted").font(.caption) }
                } else {
                    Button("Review Movement Session…", action: review)
                        .disabled(!navigation.tracking || navigation.positionProblem(movement: true) != nil)
                }
                Text(navigation.status).font(.caption).foregroundStyle(.secondary)
                Text("Automatic beacons use current fixes after you review and arm. Stale fixes pause transmission. You can view the map while armed. Source, station, connection or access changes and closing the APRS view stop the session. iPhone sending stops when the app leaves the foreground.").font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .onChange(of: navigation.fix) { _, fix in
            if let fix { latitude = fix.latitudeText; longitude = fix.longitudeText }
        }
        .onChange(of: latitude) { _, _ in coordinateChanged() }
        .onChange(of: longitude) { _, _ in coordinateChanged() }
        .onDisappear { if !navigation.armed { navigation.stop("Position editor closed; tracking stopped.") } }
        .sheet(item: Binding(get: { navigation.preview }, set: { if $0 == nil { navigation.cancelPreview() } })) { value in
            APRSMovementReviewView(navigation: navigation, review: value)
        }
    }
    private func coordinateChanged() {
        guard navigation.source != .manual, let fix = navigation.fix,
              latitude != fix.latitudeText || longitude != fix.longitudeText else { return }
        navigation.select(.manual)
    }
}

@MainActor struct APRSMovementStatusView: View {
    @ObservedObject var navigation: APRSBeaconNavigation
    var body: some View {
        if navigation.armed {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Label("Movement beaconing armed · \(navigation.submitted) submitted", systemImage: "location.fill")
                    Spacer(minLength: 4)
                    Button("Stop Movement") { navigation.stop("Movement beaconing and position tracking stopped.") }
                }
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    Text(navigation.fix?.summary(at: timeline.date) ?? "No position · RF paused").font(.caption)
                }
                Text(navigation.status).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

@MainActor struct APRSMovementReviewView: View {
    @ObservedObject var navigation: APRSBeaconNavigation
    let review: APRSMovementReview
    @State private var confirmed = false
    var body: some View {
        NavigationStack {
            Form {
                Section("Automatic RF beacon session") {
                    Text(review.radioLabel).font(.headline)
                    Text("\(review.template.callsign) · \(review.template.path.isEmpty ? "Direct RF" : review.template.path)").font(.headline)
                    Text("Position source: \(review.source.rawValue)")
                    Text(review.position.summary(at: .now)).font(.caption)
                    Text("Session: \(review.policy.sessionDescription). Moving 2–30 min; stationary 30 min; turns ≥45° with ≥100 m movement. Minimum 60 s between submissions. GPS age must stay ≤30 s; reported accuracy must be ≤100 m.")
                    if let packet = try? review.template.packet(at: review.position) {
                        Text("Example at review time; later beacons use fresh positions:").font(.caption)
                        Text(packet.tnc2).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    Toggle("I authorize automatic position beacons for this session and checked the radio frequency, modem, power, path and antenna", isOn: $confirmed)
                    Text("Arming can submit the first beacon immediately. Further beacons follow the reviewed policy. KISS does not continuously verify radio frequency, modem or power; keep those settings correct on the handheld. Transport submission does not confirm RF delivery. Stop cancels queued work; an already started submission cannot be recalled.").font(.caption).foregroundStyle(.secondary)
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        Button("Arm Movement Beaconing") { navigation.arm(review.id, confirmed: confirmed) }
                            .disabled(!confirmed || timeline.date >= review.expiresAt || ContinuousClock.now >= review.deadline || navigation.preview?.id != review.id)
                    }
                }
            }.formStyle(.grouped)
                .studioDetailPage("Review Movement Beaconing", symbol: "location",
                                  subtitle: "Automatic position reports · \(review.radioLabel)")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { navigation.cancelPreview() } } }
        }
        #if os(macOS)
        .frame(width: 560, height: 650)
        #endif
    }
}
