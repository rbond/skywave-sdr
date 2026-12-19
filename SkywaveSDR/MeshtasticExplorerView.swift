import Combine
import SwiftUI

struct MeshtasticExplorerView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @StateObject private var node: MeshtasticNodeMonitor
    @State private var tab: Tab
    private let discoverPorts: @MainActor (MeshtasticNodeMonitor) -> Void
    @State private var choice = ServiceReceiverChoice()
    @State private var antenna: ReceiverAntenna = .a
    @State private var frequency = "906.875"
    @State private var frames: [[Float]] = []
    @State private var lastFrame: Int?
    @State private var plot: RadioSnapshot?
    @State private var port = ""
    @State private var selection: UUID?

    init(session: RadioSession, tab: Tab = .overview, node: MeshtasticNodeMonitor? = nil,
         selection: UUID? = nil, discoverPorts: @escaping @MainActor (MeshtasticNodeMonitor) -> Void = { $0.refreshPorts() }) {
        self.session = session
        _tab = State(initialValue: tab)
        _node = StateObject(wrappedValue: node ?? MeshtasticNodeMonitor())
        _selection = State(initialValue: selection)
        self.discoverPorts = discoverPorts
    }

    enum Tab: String, CaseIterable, Identifiable {
        case overview = "Overview"
        case rf = "RF Activity"
        case packets = "Decoded Packets"

        var id: Self { self }
        var symbol: String {
            switch self {
            case .overview: "book"
            case .rf: "waveform"
            case .packets: "list.bullet.rectangle"
            }
        }
    }

    private let timer = Timer.publish(every: 0.06, on: .main, in: .common).autoconnect()
    private let historyDepth = 80
    private var monitoring: Bool { session.receiverActivities.contains(.meshtastic) }

    private var frequencyHz: UInt32? {
        guard let mhz = Double(frequency), (0.001...2_000).contains(mhz) else { return nil }
        return UInt32((mhz * 1_000_000).rounded())
    }

    private var device: RadioDevice? {
        guard let frequencyHz else { return nil }
        return session.receiverForDigitalReception(.meshtastic, frequency: frequencyHz, mode: .amateurFM, requestedID: choice.requestedID, antenna: antenna)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: studio ? 10 : 15) {
                if studio {
                    HStack {
                        StudioToolHeading(title: "Meshtastic Explorer", symbol: "point.3.connected.trianglepath.dotted",
                                          subtitle: "LoRa activity · USB node packets")
                        Spacer()
                        if monitoring { StudioStatus(label: "Monitoring RF", color: .green) }
                        if node.busy { StudioStatus(label: "USB session", color: .green) }
                        if !node.packets.isEmpty {
                            StudioMapMetric(title: node.example ? "example packets" : "packets",
                                            value: node.packets.count, symbol: "envelope")
                        }
                    }
                    .studioToolPanel(true)
                    StudioToolTabs("View", selection: $tab, items: Tab.allCases,
                                   title: { $0.rawValue }, symbol: { $0.symbol })
                } else {
                    Label("Meshtastic Explorer", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.title2.bold())
                    Text("Explore local LoRa activity and the packets your Meshtastic node can read.")
                        .foregroundStyle(.secondary)
                    Picker("View", selection: $tab) {
                        ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 430)
                }
                switch tab {
                case .overview: overview
                case .rf: activity
                case .packets: packets
                }
            }
            .padding(studio ? 14 : 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 780, minHeight: 535)
        .onAppear {
            antenna = session.selectedAntenna == .highZ ? .a : session.selectedAntenna
            refreshPorts()
        }
        .onReceive(timer) { _ in captureFrame() }
        .onDisappear { session.stopMeshtasticMonitor(); node.disconnect() }
        .studioToolWindow()
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 12) {
            guide("What Meshtastic does", icon: "point.3.connected.trianglepath.dotted",
                  text: "Small radios called nodes exchange short packets over LoRa. A node can relay a packet so it reaches beyond the original sender’s radio range. Local radio traffic works without cell service or an internet connection.")
            guide("Match the radio settings", icon: "slider.horizontal.3",
                  text: "Region sets the available band. The modem preset sets how LoRa is sent. The frequency slot is the center frequency. A messaging channel is a group with its own key. Start with the settings your local mesh actually uses. U.S. Long Fast normally uses 906.875 MHz, slot 20.")
            guide("Read the waterfall", icon: "waveform",
                  text: "Frequency runs left to right and new activity appears at the top. A short burst near the tuned marker may be a LoRa transmission. Other radios share the band, so visible activity alone cannot identify a Meshtastic packet.")
            guide("Read a packet", icon: "list.bullet.rectangle",
                  text: "Text is a message, node info announces an identity, position is a location a node chose to share, and telemetry reports measurements such as battery or temperature. RSSI is received power in dBm. SNR is signal relative to noise in dB. Both describe the receiving link. Hops left is the packet’s remaining relay budget.")
            guide("Public and private traffic", icon: "lock",
                  text: "A USB node supplies the packets its firmware makes available. It can read channels it has the keys for, including the standard public channel when configured for it. Private message content is available only to the intended participants. Skywave shows available content without sending messages or changing node settings.")
            guide("Try it with your gear", icon: "cable.connector",
                  text: "Use RF Activity with either SDR and a LoRa antenna. For Decoded Packets, plug a Meshtastic node into your Mac with a USB data cable, refresh the port list, and connect. Load Example lets you explore the packet fields before connecting a node.")
            HStack {
                Link("Meshtastic Getting Started", destination: URL(string: "https://meshtastic.org/docs/getting-started/joining-your-local-mesh/")!)
                Link("Encryption Guide", destination: URL(string: "https://meshtastic.org/docs/overview/encryption/")!)
            }
            .font(.callout)
        }
    }

    private func guide(_ title: String, icon: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: icon).font(.headline)
                .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .studioInsetBackground(studio, opacity: 0.25, radius: 8)
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    ServiceReceiverPicker(session: session, choice: $choice, assigned: session.assignedReceiver(for: .meshtastic))
                    if choice.showsSDRplayInput(in: session, assigned: session.assignedReceiver(for: .meshtastic), candidate: device) {
                        SDRplayAntennaPicker(antenna: $antenna).disabled(monitoring)
                    }
                    Spacer()
                    Button(monitoring ? "Stop Monitor" : "Start Monitor", action: toggleMonitor)
                        .buttonStyle(.borderedProminent)
                        .disabled(!monitoring && device == nil)
                }
                HStack {
                    TextField("Center frequency", text: $frequency).frame(width: 130)
                    Text("MHz").foregroundStyle(.secondary)
                    Menu("U.S. presets") {
                        Button("Long Fast · 906.875 MHz") { frequency = "906.875" }
                        Button("Long Turbo · 908.750 MHz") { frequency = "908.750" }
                        Button("Medium Fast · 913.125 MHz") { frequency = "913.125" }
                    }
                    Spacer()
                }
                .disabled(monitoring)
                Text(session.meshtasticStatus).font(.callout).foregroundStyle(.secondary)
            }
            .studioToolPanel(studio)
            if let plot {
                SpectrumView(bins: plot.spectrum, tuningPosition: 0.5 - Double(plot.tunerOffset) / Double(plot.inputRate))
                    .frame(height: 135).studioMapCanvas(studio)
                    .accessibilityLabel("Spectrum near the selected LoRa frequency")
                HStack {
                    let center = Double(plot.tunedFrequency + plot.tunerOffset)
                    let half = Double(plot.inputRate) / 2
                    Text(mhz(center - half))
                    Spacer()
                    Text("Tuned \(mhz(Double(plot.tunedFrequency)))")
                    Spacer()
                    Text(mhz(center + half))
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                WaterfallView(rows: frames, historyDepth: historyDepth).frame(height: 130).studioMapCanvas(studio)
                    .accessibilityLabel("LoRa band activity waterfall, newest first")
            } else if studio {
                ContentUnavailableView(monitoring ? "Waiting for RF samples" : "RF monitor stopped", systemImage: "waveform",
                                       description: Text(monitoring ? session.meshtasticStatus :
                                        "Choose a center frequency and start monitoring to see the spectrum and waterfall."))
                    .frame(maxWidth: .infinity, minHeight: 165)
                    .studioToolPanel(true)
            }
            Text("Use a LoRa antenna matched to your region. The SDR shows energy near the selected frequency. Open Decoded Packets to see what a connected Meshtastic node recognizes.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var packets: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker("USB port", selection: $port) {
                        Text("Choose a port").tag("")
                        ForEach(node.ports, id: \.self) { Text($0).tag($0) }
                    }
                    .disabled(node.busy)
                    Button("Refresh Ports", action: refreshPorts).disabled(node.busy)
                    Spacer()
                    Button("Load Example") { node.loadExample(); selection = nil }.disabled(node.busy)
                    Button(node.busy ? "Disconnect" : "Connect") {
                        if node.busy { node.disconnect() }
                        else { selection = nil; node.connect(port) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!node.busy && port.isEmpty)
                }
                Text(node.status).font(.callout).foregroundStyle(node.example ? Color.orange : Color.secondary)
            }
            .studioToolPanel(studio)
            Table(node.packets, selection: $selection) {
                TableColumn("Time") { Text($0.time.formatted(date: .omitted, time: .standard)) }.width(91)
                TableColumn("From") { Text(node.label(for: $0.sender)) }
                TableColumn("Type", value: \.kind).width(100)
                TableColumn("RSSI") { Text($0.rssi.map { "\($0) dBm" } ?? "—") }.width(70)
                TableColumn("SNR") { Text($0.snr.map { "\($0.formatted(.number.precision(.fractionLength(1)))) dB" } ?? "—") }.width(66)
                TableColumn("Hops left") { Text($0.hopsRemaining.map(String.init) ?? "—") }.width(70)
            }
            .frame(minHeight: 245)
            .studioDetailList(studio)
            .studioMapCanvas(studio)
            if let packet = node.packets.first(where: { $0.id == selection }) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(node.label(for: packet.sender)) → \(node.label(for: packet.destination)) · \(packet.kind)")
                        .font(.headline)
                    Text(packet.detail).textSelection(.enabled)
                    if packet.viaMQTT { Text("This packet passed through MQTT.").font(.caption).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .studioToolPanel(studio)
            }
            Text("Select a packet to inspect it. RSSI and SNR describe the signal at your receiving node, which may have heard a relay. Check your region, modem preset, and frequency slot if the waterfall shows activity and the packet list stays quiet.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func refreshPorts() {
        discoverPorts(node)
        if !node.ports.contains(port) { port = node.ports.count == 1 ? node.ports[0] : "" }
    }

    private func toggleMonitor() {
        if monitoring { session.stopMeshtasticMonitor(); return }
        guard let frequencyHz, let device else { return }
        let input = antenna
        choice.run(on: device, session: session) { id in
            frames = []
            plot = nil
            lastFrame = nil
            session.startMeshtasticMonitor(frequency: frequencyHz, receiverID: id, antenna: input)
        }
    }

    private func captureFrame() {
        guard monitoring else { return }
        let sample = session.snapshot(for: .meshtastic)
        guard sample.running, sample.tunedFrequency == frequencyHz, sample.inputRate > 0,
              sample.frame != lastFrame, !sample.spectrum.isEmpty else { return }
        lastFrame = sample.frame
        plot = sample
        frames.insert(sample.spectrum, at: 0)
        if frames.count > historyDepth { frames.removeLast() }
    }

    private func mhz(_ hz: Double) -> String { String(format: "%.3f MHz", hz / 1_000_000) }
}
