import SwiftUI
import Combine

struct SpectrumExplorerView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @ObservedObject var hunt: SignalHunt
    @ObservedObject var monitor: OvernightMonitor
    let showOvernight: () -> Void
    @State private var low = ""
    @State private var high = ""
    @State private var mode = ReceiverMode.shortwaveAM
    @State private var lat = ""
    @State private var lon = ""
    @State private var loading = false
    @State private var locationRequested = false
    @State private var snapshot = RadioSnapshot()
    // Keep the subscription alive across frequent detection and session updates.
    @State private var refresh = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
    @StateObject private var locator = NearbyLocation()

    private var proposed: SpectrumRange? { SpectrumRange(low, high) }
    private var location: SpectrumLocation? {
        guard let a = Double(lat), let b = Double(lon), (-90...90).contains(a), (-180...180).contains(b) else { return nil }
        return SpectrumLocation(latitude: a, longitude: b)
    }
    private var hardware: ClosedRange<UInt32>? {
        guard let device = hunt.device ?? session.listeningReceiver else { return nil }
        if device.family == .sdrplay && (snapshot.receiverAntenna ?? session.deskSession(for: device)?.antenna ?? session.selectedAntenna) == .highZ { return 1_000...30_000_000 }
        return device.family.frequencyRange
    }
    private var dial: SignalDial? {
        guard let hardware else { return nil }
        return proposed?.centeredDial(mode: mode, hardware: hardware)
    }
    private var issue: String? {
        guard let proposed else { return "Enter start and end frequencies in MHz, lowest first." }
        guard let hardware else { return "Select an SDR in Receiver Desk." }
        guard hardware.contains(proposed.lower), hardware.contains(proposed.upper) else {
            return "Outside the receiver or antenna range."
        }
        return proposed.issue(snapshot)
    }
    private var helpStatus: String {
        if monitor.running { return "A timed session is using this SDR. Choose View session to check progress. Range and detection settings unlock when it ends." }
        if let device = hunt.device, session.phoneOwns(device) { return "Skywave Remote is using this SDR. Choose a Mac-controlled receiver to monitor it here." }
        if let issue {
            if !snapshot.receiving && !snapshot.running {
                return "Start listening in Receiver Desk to use the current capture. You can also enter both range limits in MHz and choose Tune to start a supported receiver."
            }
            return issue + (snapshot.receiving ? " Use capture fills in the available span without changing your dial." : "")
        }
        if let dial, let reason = hunt.tuneIssue(dial, session) { return "Apply can monitor this range in place. " + reason }
        return "Apply range & detect keeps your dial in place. Your current monitoring range is " + (hunt.range?.label ?? "set by the receiver service") + "."
    }
    private func fill(_ span: ClosedRange<Double>) {
        low = String(format: "%.6f", span.lowerBound / 1e6)
        high = String(format: "%.6f", span.upperBound / 1e6)
    }
    private func update(_ fix: SpectrumLocation?) {
        loading = true
        Task {
            await hunt.loadDirectory(fix)
            loading = false
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    if studio {
                        StudioToolHeading(title: "Spectrum Explorer", symbol: "waveform.path.ecg",
                                          subtitle: hunt.range?.label ?? "Follow receiver service")
                    } else {
                        Label("Spectrum Explorer", systemImage: "waveform.path.ecg").font(.title2.bold())
                    }
                    Spacer()
                    Button(monitor.running ? "View session" : "Duration & overnight settings", systemImage: "timer",
                           action: showOvernight)
                    SkywaveHelpButton(.explorer, status: helpStatus)
                }
                Text(monitor.running ? "Monitoring is running. End the session to change its range or detection settings." :
                    "Changes apply to Live, watches and the next timed session. Only Tune moves the dial.")
                    .foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        rangeControls.studioToolPanel(studio, padding: 0)
                        locationControls.studioToolPanel(studio, padding: 0)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        detection.studioToolPanel(studio, padding: 0)
                        audio.studioToolPanel(studio, padding: 0)
                        if hunt.enabled, let range = hunt.range, let error = range.issue(snapshot), error != issue {
                            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        }
                    }
                }
            }.padding(studio ? 14 : 18)
        }
        .studioDetailCanvas(studio)
        .onAppear {
            snapshot = hunt.snapshot(session)
            if snapshot.running && snapshot.mode != .adsb && snapshot.mode != .ais && snapshot.mode != .hdRadio { mode = snapshot.mode }
            if let range = hunt.range { fill(range.hz) }
            else if snapshot.receiving { fill(SpectrumRange.capture(snapshot)) }
            if let fix = hunt.directory.location {
                lat = String(format: "%.4f", fix.latitude)
                lon = String(format: "%.4f", fix.longitude)
            }
        }
        .onReceive(refresh) { _ in
            snapshot = hunt.snapshot(session)
        }
    }

    private var rangeControls: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                if studio { StudioSectionHeader(title: "Frequency range", symbol: "slider.horizontal.3").foregroundStyle(StudioDeskColors.highlight) } else { Text("Frequency range").font(.headline) }
                if snapshot.receiving {
                    Text(snapshot.mode.rawValue + " · " + SignalReference.hz(Double(snapshot.tunedFrequency)))
                    let span = SpectrumRange.capture(snapshot)
                    Text(String(format: "SDR capture   %.6f – %.6f MHz", span.lowerBound/1e6, span.upperBound/1e6))
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                HStack {
                    Text(hunt.range?.label ?? "Follow receiver service").foregroundStyle(studio ? StudioDeskColors.highlight : Color.mint).monospacedDigit()
                    Spacer()
                    if hunt.range != nil { Button("Reset") { hunt.range = nil } }
                }
                Divider()
                Text("Custom range · MHz").fontWeight(.medium)
                HStack {
                    TextField("Start", text: $low)
                    Image(systemName: "arrow.right")
                    TextField("End", text: $high)
                    Button("Use capture") {
                        let span = SpectrumRange.capture(snapshot)
                        if let hardware, span.overlaps(Double(hardware.lowerBound)...Double(hardware.upperBound)) {
                            fill(span.clamped(to: Double(hardware.lowerBound)...Double(hardware.upperBound)))
                        }
                    }.disabled(!snapshot.receiving)
                }.textFieldStyle(.roundedBorder)
                if let issue, !low.isEmpty || !high.isEmpty { Text(issue).font(.callout).foregroundStyle(.orange) }
                Button("Apply range & detect") {
                    snapshot = hunt.snapshot(session)
                    guard issue == nil, let proposed else { return }
                    hunt.range = proposed
                    hunt.enabled = true
                }.buttonStyle(.borderedProminent).disabled(issue != nil)
                Divider()
                Picker("Tune mode", selection: $mode) {
                    ForEach(ReceiverMode.allCases.filter { ![.adsb, .ais, .hdRadio].contains($0) }) { Text($0.rawValue).tag($0) }
                }
                if let dial, let proposed {
                    Button("Tune to " + SignalReference.hz(Double(dial.frequency))) {
                        guard hunt.tuneIssue(dial, session) == nil else { return }
                        hunt.range = proposed
                        hunt.enabled = true
                        hunt.tune(dial, session)
                        snapshot = hunt.snapshot(session)
                    }.disabled(hunt.tuneIssue(dial, session) != nil)
                    if let error = hunt.tuneIssue(dial, session) { Text(error).foregroundStyle(.orange).font(.caption) }
                    Text("Tunes once and applies this range. The tuner offset can place the dial off center.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if proposed != nil {
                    Text("Check the mode, range width and receiver limits. Broadcast FM needs at least 8 kHz.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }.disabled(monitor.running)
    }

    private var detection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    if studio { StudioSectionHeader(title: "Detection", symbol: "scope").foregroundStyle(StudioDeskColors.highlight) } else { Text("Detection").font(.headline) }
                    Spacer()
                    SkywaveHelpButton(.detection, status: monitor.running
                        ? "Detection settings are locked for this timed session. Choose View session to check its progress."
                        : "\(hunt.sensitivity.rawValue) sensitivity starts at +\(Int(hunt.sensitivity.threshold)) dB above the noise floor. " +
                            (hunt.minimumSeconds > 0 ? "Bursts shorter than \(hunt.minimumSeconds) s can appear on the waterfall without reaching Live." : "Short bursts are included."), compact: true)
                }
                detectionSettings.disabled(monitor.running)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }
        .onChange(of: hunt.profile) { _, value in
            if value == .shortwave { hunt.hunting = true }
            else if value != .automatic { hunt.hunting = false }
        }
    }

    @ViewBuilder private var detectionSettings: some View {
        Picker("Profile", selection: $hunt.profile) {
            ForEach(SpectrumProfile.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        let resolved = hunt.profile.resolved(snapshot.receiving ? snapshot.mode : mode, hunting: hunt.hunting)
        Text((hunt.profile == .automatic ? resolved.rawValue + " · " : "") + resolved.detail)
            .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
        if resolved == .shortwave && (snapshot.receiving ? snapshot.mode : mode) != .shortwaveAM {
            Text("Choose Shortwave AM for weak carriers and schedules.").foregroundStyle(.orange)
        }
        Picker("Sensitivity", selection: $hunt.sensitivity) {
            ForEach(WaterfallDetector.Sensitivity.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
        Text("Threshold +\(Int(hunt.sensitivity.threshold)) dB above noise").font(.caption).foregroundStyle(.secondary)
        Stepper(value: $hunt.minimumSeconds, in: 0...60, step: 0.5) {
            Text(hunt.minimumSeconds == 0 ? "Include short bursts" :
                String(format: "Minimum signal   %.1f s", hunt.minimumSeconds)).monospacedDigit()
        }
        Toggle("Suppress local noise peaks", isOn: $hunt.suppressNoise)
        Toggle("Group weaker neighboring peaks", isOn: $hunt.groupRelated)
        Text("Minimum duration and grouping affect discoveries, alerts and reports. The waterfall still shows raw detections.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var locationControls: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if studio { StudioSectionHeader(title: "Listening location · optional", symbol: "mappin.and.ellipse").foregroundStyle(StudioDeskColors.highlight) } else { Text("Listening location · optional").font(.headline) }
                HStack {
                    TextField("Latitude", text: $lat)
                    TextField("Longitude", text: $lon)
                    Button("Apply") { update(location) }.disabled(location == nil || loading)
                }.textFieldStyle(.roundedBorder)
                HStack {
                    Button("Use My Location") { locationRequested = true; locator.useCurrent() }.disabled(locator.busy || loading)
                    if hunt.directory.location != nil {
                        Button("Clear") { locationRequested = false; locator.fix = nil; lat = ""; lon = ""; update(nil) }
                    }
                    if loading { ProgressView().controlSize(.small) }
                }
                if let fix = hunt.directory.location {
                    Text(String(format: "%.3f, %.3f · ", fix.latitude, fix.longitude) +
                        "\(hunt.directory.airports) airports · \(hunt.directory.repeaters) repeaters within 100 mi")
                } else if locator.busy || locationRequested {
                    Text(locator.status)
                }
                Text("Save coordinates locally in Insights → Profiles. Clear removes the current fix. Forget a saved position in Profiles. Distance and daylight are estimates.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }.disabled(monitor.running)
        .onChange(of: locator.fix) { _, fix in
            guard let fix, !monitor.running else { return }
            lat = String(format: "%.4f", fix.latitude)
            lon = String(format: "%.4f", fix.longitude)
            update(location)
        }
    }

    private var audio: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if studio { StudioSectionHeader(title: "Automatic saves", symbol: "waveform.badge.plus").foregroundStyle(StudioDeskColors.highlight) } else { Text("Automatic saves").font(.headline) }
                    Spacer()
                    SkywaveHelpButton(.watchlist, status: hunt.autoRecord ? "Watch recording is on. Only signals on the dial can supply audio." : "Automatic watch recording is off. Enable Record watched signals on the dial to save future clips.", compact: true)
                }
                Toggle("Sample strong signals on the dial", isOn: $hunt.sampleInteresting)
                Toggle("Record watched signals on the dial", isOn: $hunt.autoRecord)
                Toggle("Journal unknowns after 5 seconds", isOn: $hunt.journalUnknown)
                Text("Strong signals need 5 s and +12 dB. Saves up to 10 s of tuned audio on supported modes, once per frequency every 30 min. No automatic tuning.")
                    .foregroundStyle(.secondary).font(.caption).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }
    }
}
