import SwiftUI

/// One local tools surface for USB packets and SDR-decoded packets. Transmit
/// access always comes from the existing, explicitly enabled serial session.
@MainActor struct APRSLocalToolsView: View {
    @ObservedObject var session: RadioSession
    let source: APRSInputSource
    @State var panel: APRSDirectTool = .history
    var initialStationID: String? = nil
    var initialRecipient = ""
    private let library: APRSMessageLibrary
    private let radtel: RadtelAPRS?
    private let window: MacAPRSWindowKind?
    @ObservedObject private var store: APRSLocalToolsStore
    @ObservedObject private var serial: APRSSerialInput
    @ObservedObject private var beacon: APRSBeaconTransmitter
    @AppStorage("aprsStationCallsign") private var callsign = ""
    @AppStorage("aprsTransmitPath") private var path = ""
    @State private var recipient = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @Environment(\.studioMapDetail) private var studio

    init(session: RadioSession, source: APRSInputSource, panel: APRSDirectTool = .history,
         initialStationID: String? = nil, initialRecipient: String = "", library: APRSMessageLibrary? = nil,
         radtel: RadtelAPRS? = nil, window: MacAPRSWindowKind? = nil) {
        self.session = session; self.source = source
        self.library = library ?? .shared
        self.radtel = radtel
        self.window = window
        _panel = State(initialValue: panel); self.initialStationID = initialStationID; self.initialRecipient = initialRecipient
        store = radtel?.tools ?? (source == .sdr ? session.sdrAPRSTools : session.kenwoodRemoteAPRS.tools)
        serial = session.kenwoodRemoteAPRS.serial; beacon = session.kenwoodRemoteAPRS.beacon
    }
    private var sender: APRSPacketSender? {
        if let radtel { return radtel.messageSender() }
        guard !otherWindowOwnsSerial, source.supportsTransmission, serial.activity?.source == .kiss else { return nil }
        return serial.packetSender()
    }
    private var otherWindowOwnsSerial: Bool {
        guard radtel == nil, source != .sdr, serial.isRunning, let window else { return false }
        return window == .kenwood ? !serial.isKenwoodSession : serial.isKenwoodSession
    }
    private var settingsLocked: Bool {
        if let radtel { return radtel.messageStationLocked }
        return store.inbox.hasPending || beacon.isAutomatic || (serial.isRunning && serial.transmitEnabled)
    }
    private var blocker: String? {
        if let radtel { return radtel.messageBlocker }
        guard source.supportsTransmission else { return "This input receives APRS only. It cannot send messages, acknowledgements or beacons." }
        guard let _ = sender else { return "Start the intended KISS USB connection with Enable APRS transmit selected to send." }
        return APRSOutboundPacket.stationProblem(callsign: callsign, path: path)
    }

    private var inputTitle: String { source == .sdr ? "SDR APRS · Receive only" : source.label }
    private var receptionStatus: String {
        if otherWindowOwnsSerial { return "USB service in the other APRS window" }
        return store.isReceiving ? "Current reception + saved history" : "Saved history · reception stopped"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if studio {
                    StudioDetailHeader(title: "APRS Tools", symbol: "tray.full", subtitle: inputTitle) { dismiss() }
                    StudioAPRSTabs(panel: $panel)
                } else {
                    HStack {
                        Text(inputTitle).font(.caption.bold())
                        Spacer()
                        Text(receptionStatus).font(.caption).foregroundStyle(.secondary)
                    }.padding(.horizontal).padding(.top)
                    Picker("APRS tools", selection: $panel) {
                        ForEach(APRSDirectTool.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).padding()
                }
                toolActions
                if otherWindowOwnsSerial {
                    ContentUnavailableView("USB packet service in use", systemImage: "cable.connector",
                        description: Text("Open the other APRS window to manage its USB history, stations and messages."))
                } else {
                switch panel {
                case .history: APRSDirectHistoryView(link: store)
                case .stations:
                    APRSDirectStationsView(link: store, initialStationID: initialStationID, canCompose: source.supportsTransmission) {
                        recipient = $0; panel = .messages
                    }
                case .messages:
                    if otherWindowOwnsSerial {
                        ContentUnavailableView("USB packet service in use", systemImage: "cable.connector",
                            description: Text("Open the other APRS window to manage its messages. This window cannot send or cancel its work."))
                    } else {
                    ScrollView {
                        Group {
                            if let radtel {
                                RadtelMessagesView(receiver: radtel, initialRecipient: recipient, library: library,
                                    additionalSettings: AnyView(notificationSettings))
                            } else {
                            APRSMessageView(inbox: store.inbox, callsign: $callsign, path: $path, source: source,
                                settingsLocked: settingsLocked, transmitBlocker: blocker, send: sender,
                                connection: source == .sdr || source == .radtel ? nil : serial.packetConnection,
                                transmitRoute: source == .sdr ? nil : serial.transmitRoute(callsign: callsign, path: path), initialRecipient: recipient, library: library,
                                conversationScope: .input(source, route: source == .sdr ? nil : serial.transmitRoute(callsign: callsign, path: path),
                                    kenwoodConnection: window == .kenwood || (window == nil &&
                                        (serial.isKenwoodSession || UserDefaults.standard.string(forKey: MacAPRSSelection.kissRadioKey) == MacAPRSRadioSource.kenwood.rawValue))),
                                sourceSettings: AnyView(notificationSettings))
                            }
                        }.padding(.all, studio ? 14 : nil)
                    }
                    }
                case .health:
                    if let radtel { RadtelAPRSHealthView(receiver: radtel) }
                    else { health }
                }
                }
            }
            .studioDetailCanvas(studio)
            .navigationTitle(studio ? "" : "APRS Tools")
            .formStyle(.grouped)
            .toolbar {
                if !studio { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
            .onAppear { recipient = initialRecipient }
        }
        .frame(minWidth: 660, idealWidth: 720, minHeight: 640)
    }

    // Keep the data tools mounted so their sheets survive changes of layout.
    private var toolActions: some View {
        let layout = studio ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 0))
        return layout {
            if studio {
                StudioStatus(label: receptionStatus, color: store.isReceiving && !otherWindowOwnsSerial ? .green : .secondary)
                    .foregroundStyle(StudioDeskColors.secondary)
                Spacer(minLength: 0)
            }
            Button("Diagnostics & Support…", systemImage: "stethoscope") {
                MacDiagnosticsContext.shared.selectTarget(radtel?.endpointID.map { "ferrite:\($0)" } ?? (source == .sdr
                    ? session.assignedReceiver(for: .aprs).map { "sdr:\($0.id)" }
                    : "kenwood-usb"))
                openWindow(id: "radio-diagnostics")
            }.padding(.bottom, studio ? 0 : 8)
            APRSDataToolsButtons(link: store).padding(.bottom, studio ? 0 : 8)
        }
        .padding(.horizontal, studio ? 14 : 0)
        .padding(.bottom, studio ? 6 : 0)
    }

    private var notificationSettings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Notify for new messages to my callsign", isOn: Binding(get: { store.messageNotifications }, set: { enabled in
                Task { await store.setMessageNotifications(enabled) }
            }))
            Text("Notifications are opt-in and apply to new messages addressed to your exact callsign/SSID. Saved packets and samples do not notify.")
                .font(.caption).foregroundStyle(.secondary)
            if let notice = store.notificationNotice { Text(notice).font(.caption).foregroundStyle(.orange) }
        }
    }

    private var health: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            Form {
                if source != .sdr, !otherWindowOwnsSerial {
                    Section("Connection health") { APRSConnectionHealthView { serial.connectionHealth(inbox: store.inbox) } }
                    Section("Packet setup summary") { APRSSetupSummaryView { serial.packetSetupSummary(callsign: callsign, path: path) } }
                }
                Section("Current reception") {
                    if studio {
                        HStack(spacing: 16) {
                            StudioStatus(label: store.isReceiving ? "Active" : "Stopped",
                                         color: store.isReceiving ? .green : .secondary)
                            Text(source.label).font(.callout).foregroundStyle(StudioDeskColors.secondary)
                            Spacer(minLength: 0)
                            StudioMapMetric(title: "packets this session", value: store.sessionPacketCount, symbol: "waveform")
                            StudioMapMetric(title: "in the last minute", value: store.packetsPerMinute(at: timeline.date), symbol: "clock")
                        }
                    } else {
                        LabeledContent("Input", value: source.label)
                        LabeledContent("Session", value: store.isReceiving ? "Active" : "Stopped")
                        LabeledContent("Packets this session", value: "\(store.sessionPacketCount)")
                        LabeledContent("Packets in the last minute", value: "\(store.packetsPerMinute(at: timeline.date))")
                    }
                    if let date = store.lastLivePacketAt { LabeledContent("Last session packet", value: date.formatted()) }
                    Text("Saved station history does not verify live reception. A quiet channel can be normal; wait for a known nearby beacon before concluding reception has failed.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if source == .sdr {
                    Section("SDR and decoder") {
                        if let device = session.assignedReceiver(for: .aprs) {
                            LabeledContent("Receiver", value: device.name)
                            let snapshot = session.snapshot(forReceiver: device.id)
                            LabeledContent("Sample stream", value: snapshot?.receiving == true ? "Owning stream reports samples" : "Not confirmed")
                            if let snapshot { LabeledContent("Spectrum frame", value: "\(snapshot.frame)") }
                        } else { Text("No SDR is currently assigned to APRS.") }
                        LabeledContent("Decoder", value: "Native APRS · 1200 baud AFSK")
                        Text(session.aprsStatus).font(.caption).foregroundStyle(.secondary)
                        Text("RTL-SDR and SDRplay receive only. No RF sender, automatic acknowledgements or beacon controls are attached to this input.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if otherWindowOwnsSerial {
                    Section("USB connection") { Text("The other APRS window owns the USB packet service.").foregroundStyle(.secondary) }
                } else {
                    Section("USB connection") {
                        LabeledContent("USB", value: serial.isConnected ? "Connected" : serial.isRunning ? "Connecting / recovering" : "Stopped")
                        LabeledContent("Received serial bytes", value: "\(serial.receivedByteCount)")
                        if let date = serial.lastBytesAt { LabeledContent("Last serial data", value: date.formatted()) }
                        if serial.reconnectAttempt > 0 { LabeledContent("Connection attempt", value: "\(serial.reconnectAttempt)") }
                        LabeledContent("RF access", value: sender == nil ? "Receive only / unavailable" : "KISS transmit enabled")
                        Text(serial.status).font(.caption).foregroundStyle(.secondary)
                        Text("USB reconnect uses the existing bounded recovery policy. Pending messages and beacon schedules are cancelled on disconnect; settings changes remain in Kenwood Setup.")
                            .font(.caption).foregroundStyle(.secondary)
                        if let connection = serial.packetConnection { APRSPacketConnectionView(connection: connection) }
                    }
                }
            }
            .studioDetailList(studio)
        }
    }
}

/// Shared by the USB and direct Bluetooth tools on Mac.
struct StudioAPRSTabs: View {
    @Binding var panel: APRSDirectTool

    var body: some View {
        HStack(spacing: 4) {
            ForEach(APRSDirectTool.allCases) { tool in
                let selected = panel == tool
                Button {
                    panel = tool
                } label: {
                    Label(tool.rawValue, systemImage: tool.studioSymbol)
                        .font(.body.weight(.medium))
                        .foregroundStyle(selected ? StudioDeskColors.highlight : StudioDeskColors.secondary)
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .background(selected ? StudioDeskColors.accent.opacity(0.15) : .clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .studioDetailPanel(true, padding: 4)
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

private extension APRSDirectTool {
    var studioSymbol: String {
        switch self {
        case .history: "clock.arrow.circlepath"
        case .stations: "antenna.radiowaves.left.and.right"
        case .messages: "bubble.left.and.bubble.right"
        case .health: "waveform.path.ecg"
        }
    }
}
