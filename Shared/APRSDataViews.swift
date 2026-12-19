import Charts
import SwiftUI

@MainActor struct APRSDataToolsButtons<Source: APRSStationToolsSource>: View {
    @ObservedObject var link: Source
    @State private var selected: APRSDataPanel?
    var body: some View {
        HStack {
            Button("Telemetry", systemImage: "gauge.with.dots.needle.50percent") { selected = .telemetry }
            Button("Bulletins", systemImage: "list.bullet.rectangle") { selected = .bulletins }
        }.buttonStyle(.borderless)
        .sheet(item: $selected) { panel in
            APRSDataView(packets: link.history.recent, panel: panel,
                context: "Retained packets for this input · up to 400. History can span connections and frequencies; definitions outside this window are unavailable.")
        }
    }
}

@MainActor struct APRSDataView: View {
    let packets: [APRSPacket]
    let panel: APRSDataPanel
    let context: String
    @State private var search = ""
    @State private var kind = "All"
    @State private var selected: APRSTelemetryStation?
    @State private var inspect: APRSReceptionRecord?
    @State private var hidden: [String: UUID] = [:]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.studioMapDetail) private var studio

    // On a phone keep search, the bulletin filter and the packet context
    // scrollable with the results, including when the keyboard is up.
    private var desktopHeader: Bool {
        #if os(macOS)
        studio
        #else
        false
        #endif
    }

    private var searchField: some View {
        TextField(panel == .telemetry ? "Find telemetry station or project" : "Find source, group or bulletin text", text: $search)
            .textFieldStyle(.roundedBorder)
    }

    var body: some View {
        let snapshot = APRSDataSnapshot(packets: packets)
        NavigationStack {
            VStack(spacing: 0) {
                if desktopHeader {
                    StudioDetailHeader(title: panel.rawValue,
                        symbol: panel == .telemetry ? "gauge.with.dots.needle.50percent" : "list.bullet.rectangle",
                        subtitle: "Received data only · \(packets.count) \(packets.count == 1 ? "packet" : "packets")") { dismiss() }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                            searchField
                            if panel == .bulletins { typePicker }
                        }
                        Text(context).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .studioDetailPanel(studio)
                    .padding(.horizontal, 14).padding(.top, 12)
                }
                results(snapshot)
            }
            .studioDetailCanvas(studio)
            #if os(iOS)
            .studioDetailPage(panel.rawValue,
                              symbol: panel == .telemetry ? "gauge.with.dots.needle.50percent" : "list.bullet.rectangle",
                              subtitle: "Received data · \(packets.count) retained") { dismiss() }
            #else
            .navigationTitle(studio ? "" : panel.rawValue)
            #endif
            .toolbar {
                if !studio { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
            .sheet(item: $selected) { station in APRSTelemetryDetail(station: station, recent: packets) }
            .sheet(item: $inspect) { APRSReceptionInspectorView(record: $0) }
        }
        #if os(macOS)
        .frame(minWidth: 600, idealWidth: 680, minHeight: 600)
        #endif
    }
    private func results(_ snapshot: APRSDataSnapshot) -> some View {
        List {
            if !desktopHeader {
                Section {
                    Text(context).font(.caption).foregroundStyle(.secondary)
                    Text("Received data only.").font(.caption).foregroundStyle(.secondary)
                    searchField
                }
            }
            if panel == .telemetry { telemetry(snapshot) }
            else { bulletins(snapshot) }
            let issues = snapshot.issues.filter { $0.panel == panel }
            if !issues.isEmpty {
                Section("Not interpreted · up to 20 retained issues") {
                    ForEach(issues) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.source).bold()
                            Text(item.reason).font(.caption).foregroundStyle(.secondary)
                            Button("Inspect Original Packet") { inspect = .init(packet: item.packet, recent: packets) }
                        }
                        .frame(maxWidth: studio ? .infinity : nil, alignment: .leading)
                        .studioDetailPanel(studio)
                    }
                }
            }
        }.studioDetailList(studio)
    }

    private func telemetry(_ snapshot: APRSDataSnapshot) -> some View {
        Section("Telemetry stations") {
            let stations = snapshot.telemetry.filter { search.isEmpty || $0.id.localizedCaseInsensitiveContains(search) || ($0.definition.project?.localizedCaseInsensitiveContains(search) ?? false) }
            ForEach(stations) { station in
                Button { selected = station } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(station.id).font(.headline)
                        if let project = station.definition.project, !project.isEmpty { Text(project).font(.callout) }
                        if let sample = station.samples.last {
                            Text("Sequence \(sample.reading.sequence) · received \(sample.time.formatted())").font(.caption)
                            Text("\(station.samples.count) retained reports · raw readings and heard definitions").font(.caption).foregroundStyle(.secondary)
                        } else { Text("Definitions heard; waiting for a retained report.").font(.caption).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, studio ? 24 : 0)
                    .overlay(alignment: .trailing) {
                        if studio { Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true) }
                    }
                    .studioDetailPanel(studio)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowSeparator(studio ? .hidden : .automatic)
            }
            if stations.isEmpty {
                Text("No matching telemetry in these retained packets. Listen for T# reports and self-addressed PARM./UNIT./EQNS./BITS. definitions.")
                    .foregroundStyle(.secondary)
            }
            Text("T# decimal reports and MIC sequence reports are supported. Embedded base-91 and Mic-E telemetry are not interpreted here. Missing definitions stay unknown; labels/scaling heard later apply to subsequent reports.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var typePicker: some View {
        Picker("Type", selection: $kind) {
            Text("All").tag("All")
            ForEach(APRSDataDecoder.BulletinKind.allCases) { Text($0.rawValue).tag($0.rawValue) }
        }
    }
    private func bulletins(_ snapshot: APRSDataSnapshot) -> some View {
        Section("Bulletin board") {
            if !desktopHeader { typePicker }
            let items = snapshot.bulletins.filter {
                hidden[$0.id] != $0.packet.id && (kind == "All" || kind == $0.kind.rawValue)
                    && (search.isEmpty || "\($0.source) \($0.group ?? "") \($0.text)".localizedCaseInsensitiveContains(search))
            }
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(item.source) · \(item.address)").font(.headline)
                    Text(item.text.isEmpty ? "Empty bulletin line" : item.text).textSelection(.enabled)
                    Text("\(item.kind.rawValue) · line \(item.identifier)\(item.group.map { " · group " + $0 } ?? "")").font(.caption)
                    Text("Last heard \(item.lastHeard.formatted()) · retained copies of this version: \(item.copies)").font(.caption).foregroundStyle(.secondary)
                    if let via = item.via { Text("Third-party origin; outer source \(via)").font(.caption).foregroundStyle(.secondary) }
                    HStack {
                        Button("Inspect Packet") { inspect = .init(packet: item.packet, recent: packets) }
                        Button("Hide Until Heard Again") { hidden[item.id] = item.packet.id }
                    }.font(.caption).buttonStyle(.borderless)
                }
                .frame(maxWidth: studio ? .infinity : nil, alignment: .leading)
                .studioDetailPanel(studio)
                .padding(.vertical, 3)
                .listRowSeparator(studio ? .hidden : .automatic)
            }
            if items.isEmpty { Text("No matching BLN bulletins or announcements in these retained packets.").foregroundStyle(.secondary) }
            if !hidden.isEmpty { Button("Show Hidden Lines") { hidden = [:] } }
            Text("Latest retained line per source and BLN address, sorted by source/line. Replacements overwrite older text; repeated copies update last heard. Gaps can mean missing lines. These are received notices, not verified current warnings. Hiding affects this sheet only.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

@MainActor struct APRSTelemetryDetail: View {
    let station: APRSTelemetryStation
    let recent: [APRSPacket]
    @State private var channel = 0
    @State private var inspect: APRSReceptionRecord?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.studioMapDetail) private var studio
    private func number(_ value: Double) -> String { value.formatted(.number.precision(.significantDigits(1...8))) }
    var body: some View {
        NavigationStack {
            List {
                Section("Retained snapshot") {
                    Text("Received observations captured when this detail opened. Reopen for new reports; reception times are not sensor measurement times.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let project = station.definition.project { LabeledContent("Project", value: project) }
                    if let sample = station.samples.last {
                        LabeledContent("Sequence", value: sample.reading.sequence)
                        LabeledContent("Received", value: sample.time.formatted())
                        if let via = sample.via { Text("Third-party origin; outer source \(via)").font(.caption) }
                        if !sample.reading.comment.isEmpty { Text(sample.reading.comment).font(.callout).textSelection(.enabled) }
                    }
                }
                if let sample = station.samples.last {
                    Section("Analog channels · last retained report") {
                        ForEach(0..<5, id: \.self) { index in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("A\(index + 1) · \(sample.definition.name(index))").font(.headline)
                                if let raw = sample.reading.analog[index] {
                                    Text("Raw: \(number(raw))").font(.callout.monospaced())
                                    if let equation = sample.definition.equation(index), let value = equation.convert(raw) {
                                        Text("Scaled: \(number(value))\(sample.definition.unit(index).map { " " + $0 } ?? " · unit not heard")")
                                        Text("(\(number(equation.a))) × raw² + (\(number(equation.b))) × raw + (\(number(equation.c)))").font(.caption).foregroundStyle(.secondary)
                                    } else { Text("Scaling not available for this report\(sample.definition.unit(index).map { "; reported unit " + $0 } ?? "; unit not heard").").font(.caption).foregroundStyle(.secondary) }
                                } else { Text("Not reported").foregroundStyle(.secondary) }
                            }.padding(.vertical, 3)
                        }
                    }
                    Section("Digital channels · last retained report") {
                        if let bits = sample.reading.bits {
                            // Distinct IDs across List sections prevent native
                            // row reuse from showing analog cells as bits.
                            ForEach(5..<13, id: \.self) { channelID in
                                let index = channelID - 5
                                let active = sample.definition.sense.map { bits[index] == $0[index] }
                                LabeledContent("B\(index + 1) · \(sample.definition.name(index + 5))",
                                    value: "\(bits[index] ? "1" : "0") · \(active.map { $0 ? "Active" : "Inactive" } ?? "sense not heard")\(sample.definition.unit(index + 5).map { " · " + $0 } ?? "")")
                            }
                        } else { Text("Digital bits not reported.").foregroundStyle(.secondary) }
                    }
                    Section("Raw observations") {
                        Picker("Channel", selection: $channel) { ForEach(0..<5, id: \.self) { Text("A\($0 + 1)").tag($0) } }
                        Chart(station.samples) { item in
                            if let value = item.reading.analog[channel] {
                                PointMark(x: .value("Received", item.time), y: .value("Raw A\(channel + 1)", value))
                            }
                        }.frame(height: 180)
                        .studioDetailPanel(studio)
                        Text("Up to 120 retained reports. Raw values avoid mixing changing units/scaling; repeated RF copies may appear as separate observations. Missing values are omitted.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Inspect Last Report") { inspect = .init(packet: sample.packet, recent: recent) }
                    }
                }
                Section("Heard definitions") {
                    ForEach(station.definition.heard.keys.sorted(), id: \.self) { type in
                        LabeledContent(type, value: station.definition.heard[type]!.formatted())
                    }
                    Text("Only self-addressed definitions for the exact callsign/SSID are applied. Definitions can age out of retained history. A later definition is not applied retroactively to old observations.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .studioDetailPage(station.id + " · Telemetry", symbol: "chart.xyaxis.line",
                subtitle: "Retained reports · \(station.samples.count)") { dismiss() }
            .toolbar {
                if !studio { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
            .sheet(item: $inspect) { APRSReceptionInspectorView(record: $0) }
        }
        #if os(macOS)
        .frame(minWidth: 600, idealWidth: 680, minHeight: 650)
        #endif
    }
}
