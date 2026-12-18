import Charts
import SwiftUI

struct PinnedScanView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @State private var excluded: Set<PinnedStation.ID> = []
    @State private var priority: Set<PinnedStation.ID> = []
    @State private var threshold = 14.0
    @AppStorage("RecordPinnedScanActivity") private var recordActivity = false
    @State private var receiverChoice = ServiceReceiverChoice()
    private var running: Bool { session.activeBand == .pins }
    private var selected: [PinnedStation] { session.pinnedStations.filter { !excluded.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if studio {
                    StudioToolHeading(title: "Scan My Pins", symbol: "pin.circle",
                        subtitle: "\(selected.count) of \(session.pinnedStations.count) selected · \(selected.filter { priority.contains($0.id) }.count) priority")
                } else {
                    Label("Scan My Pins", systemImage: "pin.circle").font(.title2.bold())
                }
                Spacer()
                if let profile = session.activeProfile {
                    Label(profile.name, systemImage: "mappin.circle").foregroundStyle(.secondary)
                }
            }
            Text("Skywave pauses for active signals and checks priority stations twice per rotation. A continuous station can keep the scanner listening.")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: studio ? 9 : 12) {
                ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: running ? session.assignedReceiver : nil)
                HStack {
                    Slider(value: $threshold, in: 6...35, step: 1) { Text("Signal threshold") }
                        .frame(maxWidth: 310).disabled(running)
                    Text("\(Int(threshold)) dB").monospacedDigit()
                    Spacer()
                    Button(running ? "Stop Scan" : recordActivity ? "Start & Record" : "Start Scan") {
                        if running { session.cancelScan() }
                        else {
                            let device = session.receiverForPinScan(selected, requestedID: receiverChoice.requestedID)
                            receiverChoice.run(on: device, session: session) { id in
                                session.scanPins(selected, priority: priority, threshold: Float(threshold),
                                                 recordActivity: recordActivity, receiverID: id)
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!running && (session.scanning || selected.isEmpty))
                }
                ScanRecordingOption(inbox: session.transmissionInbox, enabled: $recordActivity, scanning: running)
                if studio {
                    StudioStatus(label: session.pinScanStatus, color: running ? .green : .secondary)
                        .help(session.pinScanStatus)
                } else { Text(session.pinScanStatus).font(.callout) }
            }
            .studioToolPanel(studio, padding: 12)
            if session.pinnedStations.isEmpty {
                ContentUnavailableView("No Pinned Stations", systemImage: "pin", description: Text("Pin stations from a scan or channel list to get started."))
            } else {
                List(session.pinnedStations) { station in
                    HStack(spacing: 12) {
                        Toggle(isOn: Binding(
                            get: { !excluded.contains(station.id) },
                            set: { if $0 { excluded.remove(station.id) } else { excluded.insert(station.id) } }
                        )) {
                            VStack(alignment: .leading) {
                                Text(station.name).fontWeight(.medium)
                                Text("\(station.frequencyLabel) · \(station.mode.rawValue)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .disabled(running)
                        Spacer()
                        if session.pinScanHit == station.id {
                            Label("Active", systemImage: "waveform").foregroundStyle(.green)
                        }
                        Button {
                            if priority.contains(station.id) { priority.remove(station.id) }
                            else { priority.insert(station.id) }
                        } label: {
                            Label("Priority", systemImage: priority.contains(station.id) ? "star.fill" : "star")
                                .foregroundStyle(priority.contains(station.id) ? .yellow : .secondary)
                        }
                        .buttonStyle(.borderless)
                        .disabled(running || excluded.contains(station.id))
                        .accessibilityAddTraits(priority.contains(station.id) ? .isSelected : [])
                    }
                }
                .studioDetailList(studio)
                .studioToolPanel(studio, padding: 0)
            }
        }
        .padding(studio ? 14 : 20)
        .frame(minWidth: 580, minHeight: 420)
        .onChange(of: session.activeProfileID) { _, _ in
            excluded.removeAll()
            priority.removeAll()
        }
        .onDisappear { if running { session.cancelScan() } }
        .studioToolWindow()
    }
}

private struct ScanRecordingOption: View {
    @ObservedObject var inbox: TransmissionInbox
    @Binding var enabled: Bool
    let scanning: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle("Record activity to Transmission Inbox", isOn: $enabled)
                    .disabled(scanning)
                    .help("Save local audio clips when the scan pauses on an active channel.")
                Spacer()
                Button("Open Inbox") { openWindow(id: "transmission-inbox") }
            }
            if enabled {
                Text("Clips appear when a signal goes quiet or after \(TransmissionCapture.maximumSeconds) seconds on a continuous signal.")
                    .font(.caption).foregroundStyle(.secondary)
                if let error = inbox.error {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }
}

struct AntennaTestView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @State private var receiverChoice = ServiceReceiverChoice()
    @State private var plan = AntennaPlan.fm
    @State private var selection: PinnedStation.ID?
    private var running: Bool { session.activeBand == .antenna }
    private var hasA: Bool { !session.antennaA.isEmpty }
    private var hasB: Bool { !session.antennaB.isEmpty }
    private var rows: [AntennaTarget] { session.antennaTargets }
    private var selected: AntennaTarget? { rows.first { $0.id == selection } ?? rows.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if studio {
                HStack {
                    StudioToolHeading(title: "Antenna A/B Test", symbol: "antenna.radiowaves.left.and.right",
                                      subtitle: "Compare signal margin on the same channels")
                    Spacer()
                    StudioMapMetric(title: session.antennaA.count == 1 ? "A reading" : "A readings",
                                    value: session.antennaA.count, symbol: "a.circle")
                    StudioMapMetric(title: session.antennaB.count == 1 ? "B reading" : "B readings",
                                    value: session.antennaB.count, symbol: "b.circle")
                }
            } else {
                Label("Antenna A/B Test", systemImage: "antenna.radiowaves.left.and.right").font(.title2.bold())
            }
            Text("Measure antenna A, swap to antenna B, then repeat the same channels. Keep the same receiver and test location.")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: studio ? 9 : 14) {
                ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: session.antennaReceiver)
                HStack {
                    Picker("Channel list", selection: $plan) {
                        ForEach(AntennaPlan.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .frame(width: 245)
                    .disabled(session.scanning || !rows.isEmpty)
                    Button("Reset") { session.resetAntennaTest(); selection = nil }
                        .disabled(session.scanning || rows.isEmpty)
                    Spacer()
                    if running {
                        Button("Stop Test", action: session.cancelScan)
                    } else {
                        Button(hasA ? "Redo A" : "Run A") { measure(second: false) }
                            .disabled(session.scanning || plan.targets(pins: session.pinnedStations).isEmpty)
                        Button(hasB ? "Redo B" : "Run B") { measure(second: true) }
                            .buttonStyle(.borderedProminent)
                            .disabled(session.scanning || !hasA)
                    }
                }
                if studio {
                    StudioScanProgress(running: running, progress: session.antennaProgress, status: session.antennaStatus)
                } else {
                    ProgressView(value: session.antennaProgress)
                    Text(session.antennaStatus).font(.callout)
                }
            }
            .studioToolPanel(studio, padding: 12)
            if let selected, hasA { comparisonChart(selected) }
            if hasA {
                Table(rows, selection: $selection) {
                    TableColumn("Channel") { Text($0.name) }
                    TableColumn("Frequency") {
                        Text(PinnedStation(frequency: $0.frequency, mode: $0.mode, name: $0.name).frequencyLabel)
                    }.width(110)
                    TableColumn("A signal / noise") { Text(readingLabel(session.antennaA[$0.id])) }.width(125)
                    TableColumn("B signal / noise") { Text(readingLabel(session.antennaB[$0.id])) }.width(125)
                    TableColumn("Margin change") { target in
                        if let a = session.antennaA[target.id], let b = session.antennaB[target.id] {
                            Text(String(format: "%+.1f dB", b.margin - a.margin))
                                .foregroundStyle(b.margin > a.margin ? Color.green : Color.primary)
                        } else { Text("—") }
                    }.width(105)
                }
                .frame(minHeight: studio ? 135 : 180)
                .studioDetailList(studio)
                .studioToolPanel(studio, padding: 0)
            } else if studio {
                ContentUnavailableView("Waiting for antenna A", systemImage: "chart.bar.xaxis",
                    description: Text("Run A to establish the baseline for this channel list."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { Spacer() }
            Text("Signal and noise are relative dBFS. Compare the same channel across both runs. Automatic gain and changing transmissions can affect readings.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(studio ? 14 : 20)
        .frame(minWidth: 810, minHeight: 570)
        .onDisappear { if running { session.cancelScan() } }
        .studioToolWindow()
    }

    private struct Bar: Identifiable {
        let id: String
        let margin: Float
    }

    private func measure(second: Bool) {
        let device = session.receiverForAntennaTest(plan, second: second, requestedID: receiverChoice.requestedID)
        receiverChoice.run(on: device, session: session) { id in
            session.measureAntenna(plan, second: second, receiverID: id)
        }
    }

    private func comparisonChart(_ target: AntennaTarget) -> some View {
        let bars = [session.antennaA[target.id].map { Bar(id: "A", margin: $0.margin) },
                    session.antennaB[target.id].map { Bar(id: "B", margin: $0.margin) }].compactMap { $0 }
        return VStack(alignment: .leading, spacing: 6) {
            Text("\(target.name) · Signal above noise").font(.headline)
            Chart(bars) { bar in
                BarMark(x: .value("Margin (dB)", bar.margin), y: .value("Antenna", bar.id))
                    .foregroundStyle(bar.id == "A" ? Color.cyan : Color.orange)
            }
            .chartXAxisLabel("dB")
            .frame(height: 105)
        }
        .padding(10)
        .background(.quaternary.opacity(studio ? 0 : 0.22), in: RoundedRectangle(cornerRadius: 9))
        .studioToolPanel(studio, padding: 0)
    }

    private func readingLabel(_ reading: RFReading?) -> String {
        guard let reading else { return "—" }
        return String(format: "%.0f / %.0f dBFS", reading.signal, reading.noise)
    }
}
