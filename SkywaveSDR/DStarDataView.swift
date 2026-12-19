import SwiftUI

extension DStarDataEndpoint {
    func pickerName(in endpoints: [Self]) -> String {
        let title = "\(name) · \(kind.rawValue)"
        guard endpoints.contains(where: { $0.kind == kind && $0.name == name && $0.id != id }) else { return title }
        return "\(title) · \(URL(fileURLWithPath: path).lastPathComponent)"
    }
}

struct DStarDataView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @StateObject private var model: DStarDataModel
    private let discover: () -> [DStarDataEndpoint]
    @AppStorage("DStarDataEndpoint") private var endpointID = ""
    @State private var endpoints: [DStarDataEndpoint] = []
    @State private var mode = DStarDataMode.normal
    @State private var format = DStarDataFormat.text
    @State private var ending = DStarDataEnding.lf
    @State private var setupConfirmed = false
    @State private var allowSending = false
    @State private var draft = ""
    @State private var review: DStarDataReview?
    @State private var error: String?

    init(model: DStarDataModel? = nil, discover: @escaping () -> [DStarDataEndpoint] = DStarDataEndpoint.discover) {
        self.discover = discover
        _model = StateObject(wrappedValue: model ?? DStarDataModel())
    }
    private var endpoint: DStarDataEndpoint? { endpoints.first { $0.id == endpointID } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: studio ? 12 : 16) {
                if studio {
                    HStack {
                        StudioToolHeading(title: "D-STAR Text / Data", symbol: "text.bubble",
                                          subtitle: "TH-D74 · Transparent data stream decoded by the handheld")
                        Spacer()
                        StudioStatus(label: model.phase.rawValue, color: phaseColor)
                    }
                    .studioToolPanel(true)
                } else {
                    Label("D-STAR Text / Data", systemImage: "text.bubble").font(.title2.bold())
                    Text("A separate transparent digital-data stream. The handheld performs D-STAR processing; this is not APRS/KISS or a decoded RF display.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                connection
                VStack(alignment: .leading, spacing: 5) {
                    if studio {
                        HStack(spacing: 18) {
                            StudioMapMetric(title: "bytes received", value: model.receivedBytes, symbol: "arrow.down.circle")
                            StudioMapMetric(title: "bytes written to radio", value: model.writtenBytes, symbol: "arrow.up.circle")
                        }
                    } else {
                        Label(model.phase.rawValue, systemImage: model.phase == .failed ? "exclamationmark.triangle" : "circle.fill")
                            .font(.headline).foregroundStyle(phaseColor)
                    }
                    Text(!model.active ? model.blocker(for: endpoint?.id) ?? model.status : model.status)
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if !studio {
                        Text("\(model.receivedBytes) bytes received · \(model.writtenBytes) written to radio")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: studio ? 52 : 90, alignment: .topLeading)
                .studioToolPanel(studio)
                KenwoodControlRecoveryView()
                transcript
                composer
                setup
            }
            .groupBoxStyle(StudioRadioSectionStyle(studio: studio))
            .padding(studio ? 14 : 20).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 650, minHeight: 620)
        .onAppear(perform: refresh)
        .onDisappear { model.stop() }
        .onChange(of: endpointID) { _, _ in setupConfirmed = false; allowSending = false }
        .onChange(of: mode) { _, _ in setupConfirmed = false; allowSending = false }
        .onChange(of: model.phase) { _, phase in
            if phase == .stopped || phase == .failed { allowSending = false; review = nil }
        }
        .sheet(item: $review) { item in
            DStarSendReview(item: item, model: model, cancel: { review = nil }) {
                do { try model.send(item); review = nil }
                catch { review = nil; self.error = error.localizedDescription }
            }
        }
        .alert("D-STAR data", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
        .studioToolWindow()
    }

    private var phaseColor: Color {
        model.phase == .failed ? .orange : model.phase == .connected ? .green : .secondary
    }

    private var connection: some View {
        GroupBox("Digital-data connection") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Port", selection: $endpointID) {
                    Text("Select TH-D74 data port").tag("")
                    ForEach(endpoints) { Text($0.pickerName(in: endpoints)).tag($0.id) }
                    if !endpointID.isEmpty && endpoint == nil { Text("Saved port unavailable").tag(endpointID) }
                }.disabled(model.active)
                Picker("Radio setting", selection: $mode) {
                    ForEach(DStarDataMode.allCases) { Text($0.rawValue).tag($0) }
                }.disabled(model.active)
                Text("This selection labels the session; set the matching normal/fast data mode on the handheld. Skywave does not query, detect or change it.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("I have configured DV/DR, Menu 984 routing and station/repeater callsigns on the handheld", isOn: $setupConfirmed)
                    .disabled(model.active)
                Toggle("Enable reviewed sending for this connection", isOn: $allowSending).disabled(model.active)
                HStack {
                    Button("Refresh Ports", action: refresh).disabled(model.active)
                    Spacer()
                    Button(model.active ? "Disconnect" : allowSending ? "Connect with Sending Enabled" : "Open Receive-only") {
                        if model.active { model.stop() }
                        else { model.start(endpointID: endpointID, mode: mode, allowSending: allowSending, setupConfirmed: setupConfirmed) }
                    }.buttonStyle(.borderedProminent)
                        .disabled(model.phase == .stopping || (!model.active && (endpoint == nil || !setupConfirmed || model.blocker(for: endpoint?.id) != nil)))
                }
            }.padding(8)
        }
    }

    private var transcript: some View {
        GroupBox("Received / sent stream segments") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Quiet connections stay Connected; received bytes do not prove sender identity or delivery integrity.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear History") { model.clearHistory() }.disabled(model.records.isEmpty)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if model.records.isEmpty { Text("No stream data yet.").foregroundStyle(.secondary).padding(12) }
                        ForEach(model.records) { record in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(record.time.formatted(date: .omitted, time: .standard)) · \(record.direction.rawValue) · \(record.bytes.count) bytes")
                                    .font(.caption.weight(.semibold))
                                Text(record.connection).font(.caption2).foregroundStyle(.secondary).lineLimit(1).help(record.connection)
                                Text(verbatim: DStarDataCodec.display(record.bytes)).font(.callout.monospaced()).textSelection(.enabled)
                                Text(record.detail).font(.caption2).foregroundStyle(.secondary)
                                DisclosureGroup("Hex bytes") {
                                    Text(DStarDataCodec.hex(record.bytes)).font(.caption.monospaced()).textSelection(.enabled)
                                }.font(.caption)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Divider()
                        }
                    }.padding(8)
                }
                .frame(height: 260)
                .studioDetailCanvas(studio)
            }.padding(8)
        }
    }

    private var composer: some View {
        GroupBox("Compose data") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker("Format", selection: $format) { ForEach(DStarDataFormat.allCases) { Text($0.rawValue).tag($0) } }
                    Picker("Text ending", selection: $ending) { ForEach(DStarDataEnding.allCases) { Text($0.rawValue).tag($0) } }
                        .disabled(format == .hex)
                }
                TextEditor(text: $draft).font(.body.monospaced()).frame(height: 90)
                    .studioDetailList(studio)
                    .accessibilityLabel("D-STAR outgoing data draft")
                HStack {
                    Text("Up to 256 bytes per send. Typing does not send. Hex ignores the text-ending setting.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Review Send…") {
                        do { review = try model.review(draft, format: format, ending: ending) }
                        catch { self.error = error.localizedDescription }
                    }.disabled(!model.canSend || draft.isEmpty)
                }
                Text("Writing bytes may automatically key the radio. Destination, callsigns and frequency come from the handheld. A completed serial write is not an RF or recipient acknowledgement; no retries or automatic replies are sent.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(8)
        }
    }

    private var setup: some View {
        GroupBox("Handheld setup") {
            VStack(alignment: .leading, spacing: 8) {
                Text("1. Stop other Kenwood sessions. Choose the DV/DR frequency, MYCALL, destination and repeater routing on the radio.")
                Text("2. Set Menu 984 (DV/DR) to USB, or Bluetooth for a paired SPP serial port. Menu 618 controls which received data frames are output; All is useful for reception.")
                Text("3. In DV/DR, F → MODE → 6 toggles Data Mode; DATA on the display means fast data is enabled. Menu 614 controls data TX end timing. For normal DV data, turn fast Data Mode off and use compatible peer software. These are handheld settings, not automatic Skywave controls.")
                Text("USB uses the connected TH-D74 serial device. Bluetooth is experimental and requires a paired TH-D74 callout serial port exposed by macOS; native RFCOMM discovery/pairing is not included. If no Bluetooth port appears, use USB.")
                Text("This window sends no CAT commands, KISS frames, test strings, keepalives or automatic ACKs. It adds no radio-message protocol or file-transfer framing. History is bounded and kept in memory. Text/data and sending remain Mac-only; iPhone access is blocked while the Kenwood data interface is reserved.")
                Link("Kenwood manual · digital data and Menu 984", destination: URL(string: "https://www.kenwood.com/usa/Support/pdf/TH-D74A_D74E.pdf")!)
            }.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }
    }

    private func refresh() {
        endpoints = discover()
        if endpointID.isEmpty, endpoints.count == 1 { endpointID = endpoints[0].id }
    }
}

struct DStarSendReview: View {
    @Environment(\.studioMapDetail) private var studio
    let item: DStarDataReview
    @ObservedObject var model: DStarDataModel
    let cancel: () -> Void
    let send: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if studio {
                StudioToolHeading(title: "Review D-STAR Send", symbol: "doc.text.magnifyingglass", subtitle: item.endpoint)
            } else {
                Text("Review D-STAR Send").font(.title2.bold())
                Text(item.endpoint).font(.callout)
            }
            Text("\(item.bytes.count) bytes · \(item.mode.rawValue) declared · review expires in 60 seconds").font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if studio { StudioSectionHeader(title: "Text", symbol: "text.alignleft") }
                    Text(verbatim: DStarDataCodec.display(item.bytes)).textSelection(.enabled)
                    if studio { StudioSectionHeader(title: "Hex bytes", symbol: "number") }
                    Text(DStarDataCodec.hex(item.bytes)).font(.caption.monospaced()).textSelection(.enabled)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 180)
            .studioToolPanel(studio)
            Text("Confirm the handheld’s frequency and destination before sending. These exact bytes will be written once; the radio may transmit them automatically.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel", action: cancel)
                Spacer()
                Button("Send These Bytes Once", action: send)
                    .buttonStyle(.borderedProminent).disabled(!model.canSend)
            }
        }.padding(20).frame(width: 560)
        .studioDetailCanvas(studio)
    }
}
