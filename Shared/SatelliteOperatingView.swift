import SwiftUI
import Combine
#if os(iOS)
import UIKit
import AVFoundation

@MainActor private final class SatelliteFieldFeedback: ObservableObject {
    private let speech = AVSpeechSynthesizer()
    func cue(_ text: String, spoken: Bool, haptics: Bool) {
        if haptics { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        if spoken {
            speech.stopSpeaking(at: .immediate)
            let utterance = AVSpeechUtterance(string: text)
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.9
            speech.speak(utterance)
        }
    }
    func stop() { speech.stopSpeaking(at: .immediate) }
}
#endif

struct SatelliteOperatingView: View {
    let satellite: SatelliteRecord
    let observer: SatelliteObserver
    let pass: SatellitePass
    let minimumElevation: Double
    @ObservedObject var store: SatellitePlannerStore
    @Binding var profileID: UUID?
    @Binding var downlinkID: String
    @Binding var frequencyText: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.studioMapDetail) private var studio
    @State private var now = Date()
    @State private var rehearsal = false
    @State private var offset = 0.0
    @State private var lastPhase: SatelliteOperatingPhase?
    @State private var lastRadioHz: Double?
    @State private var lastSpokenAt = Date.distantPast
    #if os(iOS)
    @StateObject private var feedback = SatelliteFieldFeedback()
    @State private var spoken = false
    @State private var haptics = false
    @State private var keepAwake = false
    @State private var previousIdleTimerDisabled: Bool?
    #endif
    // The pass detail refreshes every second. Retain this publisher across those
    // parent updates so its subscription isn't restarted before it can fire.
    @State private var clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private var clockObserver: SatelliteObserver { store.observerForDisplay(observer) }
    private var date: Date { rehearsal ? pass.start.addingTimeInterval(offset) : now }
    private var downlink: SatelliteDownlink? { satellite.downlinks.first { $0.id == downlinkID } ?? satellite.downlinks.first }
    private var nominal: Double? {
        guard let link = downlink, let mhz = Double(frequencyText), mhz.isFinite else { return nil }
        let hz = mhz * 1e6
        return hz >= link.frequencyHz && hz <= (link.upperHz ?? link.frequencyHz) + 0.01 ? hz : nil
    }
    private var profile: SatelliteRadioProfile? { store.library.profiles.first { $0.id == profileID } }
    private var snapshot: Result<SatelliteOperatingSnapshot, Error> {
        Result { try SatelliteOperatingSnapshot.make(satellite: satellite, observer: observer, pass: pass,
            date: date, nominalHz: nominal, mode: downlink?.mode ?? "", profile: profile) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: studio ? 12 : 20) {
                    header
                    switch snapshot {
                    case .success(let value):
                        tracking(value)
                    case .failure(let error):
                        ContentUnavailableView("Prediction unavailable", systemImage: "exclamationmark.triangle",
                                               description: Text(error.localizedDescription))
                    }
                    controls.studioDetailPanel(studio, padding: 14)
                }.padding()
            }
            .studioDetailCanvas(studio)
            .navigationTitle(satellite.name)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .onReceive(clock) { tick in
            #if os(iOS)
            guard scenePhase == .active else { return }
            #endif
            // Mac sheets can report an inactive scene while still visible.
            now = tick
            #if os(iOS)
            sendGuidance()
            #endif
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { now = Date() }
            #if os(iOS)
            updateIdleTimer()
            if phase != .active { feedback.stop(); lastPhase = nil; lastRadioHz = nil }
            #endif
        }
        .onChange(of: rehearsal) { _, _ in
            now = Date(); lastPhase = nil; lastRadioHz = nil
            #if os(iOS)
            feedback.stop()
            #endif
        }
        .onAppear { now = Date() }
        #if os(iOS)
        .onChange(of: keepAwake) { _, _ in updateIdleTimer() }
        .onChange(of: spoken) { _, enabled in if !enabled { feedback.stop() } }
        .onAppear {
            previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
        }
        .onDisappear {
            feedback.stop()
            if let previousIdleTimerDisabled { UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled }
        }
        #endif
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            #if os(iOS)
            if studio {
                PhoneStudio.heading("Work This Pass", symbol: "antenna.radiowaves.left.and.right",
                                    subtitle: "\(observer.name)\(observer.gridSquare.map { " · \($0)" } ?? "")")
            } else {
                Label("Work This Pass", systemImage: "antenna.radiowaves.left.and.right").font(.title2.bold())
            }
            #else
            if studio {
                StudioToolHeading(title: "Live Tracking Dashboard", symbol: "antenna.radiowaves.left.and.right",
                                  subtitle: "\(satellite.name) · \(observer.name)\(observer.gridSquare.map { " · \($0)" } ?? "")")
            } else {
                Label("Live Tracking Dashboard", systemImage: "antenna.radiowaves.left.and.right").font(.title2.bold())
            }
            #endif
            if !studio { Text("\(observer.name)\(observer.gridSquare.map { " · \($0)" } ?? "")").font(.headline) }
            Text("\(clockObserver.format(pass.start, time: .shortened)) – \(clockObserver.format(pass.end, date: .omitted, time: .shortened)) · \(clockObserver.timeZoneLabel)")
                .font(.caption).foregroundStyle(.secondary)
            if let current = store.library.observer, !current.sameSite(as: observer) {
                Label("This pass uses its saved location, which differs from your current planning site. Recalculate for your field location before using these bearings.", systemImage: "location.slash")
                    .font(.callout).foregroundStyle(.orange)
            }
            if let epoch = satellite.elements.epoch, abs(min(pass.end, max(pass.start, date)).timeIntervalSince(epoch)) > 3 * 86400 {
                Label("Older orbital elements. Refresh on the Mac and download before leaving when possible.", systemImage: "clock.badge.exclamationmark")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func tracking(_ value: SatelliteOperatingSnapshot) -> some View {
        VStack(alignment: .leading, spacing: studio ? 9 : 18) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(rehearsal ? "Rehearsal" : value.phase.rawValue,
                          systemImage: rehearsal ? "play.rectangle" : value.phase == .active ? "dot.radiowaves.left.and.right" : "clock")
                        .font(.headline).foregroundStyle(rehearsal ? .orange : SatelliteColors.accent(studio))
                    Text(value.phase == .upcoming ? "Starts in" : value.phase == .active ? "Time remaining" : "Selected pass has finished")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if value.phase != .ended {
                    Text(SatelliteOperatingSnapshot.countdown(value.countdown)).font(.system(size: 34, weight: .bold, design: .monospaced))
                        .minimumScaleFactor(0.6).lineLimit(1)
                }
            }
            Text(value.phase == .upcoming ? "Acquisition direction and receive setting at the start of this pass" : value.phase == .ended ? "Final direction and receive setting at the end of this pass" : "\(rehearsal ? "Preview" : "Current predicted") antenna direction · \(clockObserver.format(value.date, date: .omitted))")
                .font(.caption).foregroundStyle(.secondary)
            #if os(macOS)
            HStack(alignment: .top, spacing: studio ? 12 : 22) {
                VStack(alignment: .leading, spacing: 16) {
                    pointing(value)
                    receiveSetting(value)
                    Label(value.visibility.illumination.rawValue, systemImage: value.visibility.illumination.symbol)
                        .foregroundStyle(studio ? Color.primary : value.visibility.illumination.color, value.visibility.illumination.color)
                    Text(value.visibility.visualDescription).font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, minHeight: studio ? 386 : nil, alignment: .topLeading)
                    .studioDetailPanel(studio, padding: 12)
                VStack(alignment: .leading, spacing: 16) {
                    skyPlot(value)
                    groundTrack(value)
                }.frame(maxWidth: .infinity).studioDetailPanel(studio, padding: 12)
            }
            #else
            pointing(value)
            receiveSetting(value)
            SatelliteVisibilityIndicator(visibility: value.visibility, minimumElevation: minimumElevation)
            skyPlot(value)
            groundTrack(value)
            #endif
            Text("Predicted position · Offline map · Receive guidance only. Tune your radio manually.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func pointing(_ value: SatelliteOperatingSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 22) {
                metric("AZIMUTH · TRUE", value: "\(Int(value.point.azimuth.rounded()) % 360)°", color: SatelliteColors.accent(studio))
                Spacer(minLength: 0)
                metric("ELEVATION", value: "\(Int(value.point.elevation.rounded()))°", color: .primary)
            }
            Text("Bearings use true north at \(observer.name). Sky plot: north up, center overhead.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func skyPlot(_ value: SatelliteOperatingSnapshot) -> some View {
        HStack(alignment: .top) {
            SatelliteSkyPlot(pass: pass, current: value.point, illumination: value.visibility.illumination)
                .frame(width: 150, height: 150)
            Spacer()
            VStack(alignment: .trailing, spacing: 10) {
                Text("\(Int(value.point.rangeKm)) km range").monospacedDigit()
                Text("Peak \(Int(pass.maximumElevation))°")
                Text(clockObserver.format(pass.peak, date: .omitted)).monospacedDigit()
                Text("Cutoff \(Int(minimumElevation))°").font(.caption).foregroundStyle(.secondary)
            }.font(.subheadline)
        }
    }

    private func groundTrack(_ value: SatelliteOperatingSnapshot) -> some View {
        SatelliteOfflineMap(observer: observer, pass: pass, current: value.point, illumination: value.visibility.illumination)
            .frame(height: 220)
    }

    private func metric(_ title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.bold()).foregroundStyle(.secondary)
            Text(value).font(.system(size: 54, weight: .bold, design: .rounded)).monospacedDigit()
                .foregroundStyle(color).minimumScaleFactor(0.5).lineLimit(1)
        }.accessibilityElement(children: .combine)
    }

    private func receiveSetting(_ value: SatelliteOperatingSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if let hz = value.radioHz, let profile {
                Text("SET \(profile.name.uppercased()) · \(downlink?.mode ?? "")").font(.caption.bold())
                Text("\(SatellitePassView.mhz(hz)) MHz")
                    .font(.system(size: 36, weight: .bold, design: .monospaced)).foregroundStyle(SatelliteColors.accent(studio))
                    .minimumScaleFactor(0.5).lineLimit(1)
                if let next = value.nextChange {
                    Text("Next: \(SatellitePassView.mhz(next.radioHz)) MHz at \(clockObserver.format(next.date, date: .omitted))")
                        .font(.headline.monospacedDigit())
                    Text("In \(SatelliteOperatingSnapshot.countdown(next.date.timeIntervalSince(date))) · step changes sampled every \(Int(max(5, pass.duration / 2000))) seconds")
                        .font(.caption).foregroundStyle(.secondary)
                } else { Text(value.phase == .ended ? "Pass complete" : "No further receive step changes in this pass").font(.subheadline) }
            } else {
                Text(nominal == nil ? "Choose a nominal downlink frequency below to show receive tuning." : "No compatible receive setting in this profile. Choose another profile or edit its bands and modes.")
                    .foregroundStyle(.orange)
            }
            if let exact = value.exactHz, let nominal {
                Text("Exact receive \(SatellitePassView.mhz(exact)) MHz · Doppler \((exact - nominal).formatted(.number.precision(.fractionLength(0)).sign(strategy: .always()))) Hz")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding()
            .background(.cyan.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !studio { Divider() }
            Text("Receive setup").font(.headline)
            Picker("Downlink", selection: $downlinkID) {
                ForEach(satellite.downlinks) { Text("\($0.name) · \($0.mode)").tag($0.id) }
            }
            TextField("Nominal downlink (MHz)", text: $frequencyText).textFieldStyle(.roundedBorder)
                #if os(iOS)
                .keyboardType(.decimalPad)
                #endif
            if downlink?.isPassband == true {
                Text("Select the signal you want within \(SatellitePassView.mhz(downlink!.frequencyHz))–\(SatellitePassView.mhz(downlink!.upperHz!)) MHz. A passband preview frequency does not identify an active voice channel.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Radio profile", selection: $profileID) {
                Text("Choose a radio").tag(nil as UUID?)
                ForEach(store.library.profiles) { Text($0.name).tag(Optional($0.id)) }
            }
            Toggle("Rehearse this pass", isOn: $rehearsal)
            if rehearsal {
                Slider(value: $offset, in: 0...max(1, pass.duration)).accessibilityLabel("Rehearsal time during pass")
                Text("Preview: \(clockObserver.format(pass.start.addingTimeInterval(offset), date: .omitted)) · Turn off rehearsal to follow current time.")
                    .font(.caption).foregroundStyle(.orange)
            }
            #if os(iOS)
            Toggle("Spoken directions and tuning cues", isOn: $spoken)
            Toggle("Haptics for pass and tuning changes", isOn: $haptics)
            Toggle("Keep screen awake while tracking", isOn: $keepAwake)
            Text("Guidance runs while this screen is open and the app is active. Spoken directions repeat about every 30 seconds during the pass. Rehearsal is silent.")
                .font(.caption).foregroundStyle(.secondary)
            #endif
        }
    }

    #if os(iOS)
    @MainActor private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = keepAwake && scenePhase == .active ? true : previousIdleTimerDisabled ?? false
    }
    @MainActor private func sendGuidance() {
        guard !rehearsal, scenePhase == .active, case .success(let value) = snapshot else { return }
        let phaseChanged = lastPhase != nil && lastPhase != value.phase
        let frequencyChanged = lastRadioHz != nil && value.radioHz != nil && lastRadioHz != value.radioHz
        lastPhase = value.phase; lastRadioHz = value.radioHz
        let periodic = value.phase == .active && now.timeIntervalSince(lastSpokenAt) >= 30
        guard phaseChanged || value.phase == .active && frequencyChanged || spoken && periodic else { return }
        var message = value.phase.rawValue
        if value.phase == .active {
            message += ". Azimuth \(Int(value.point.azimuth.rounded()) % 360) degrees true. Elevation \(Int(value.point.elevation.rounded())) degrees."
            if let hz = value.radioHz { message += " Receive \(SatellitePassView.mhz(hz)) megahertz." }
        }
        feedback.cue(message, spoken: spoken, haptics: haptics && (phaseChanged || frequencyChanged))
        lastSpokenAt = now
    }
    #endif
}
