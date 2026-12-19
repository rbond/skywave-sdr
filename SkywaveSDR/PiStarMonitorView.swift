import Charts
import SwiftUI

struct PiStarMonitorView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @AppStorage("PiStarAddress") private var address = "192.168.1.78"
    @AppStorage("PiStarCallsignFilter") private var callsign = ""
    @State private var host: String?
    @State private var status: PiStarStatus?
    @State private var reachable: Bool?
    @State private var feedAvailable = false
    @State private var lastCheck: Date?
    @State private var calls: [PiStarCall] = []
    @State private var history: [String: PiStarCall] = [:]
    @State private var connectionEvents: [ConnectionEvent] = []

    enum Page: String, CaseIterable {
        case lastHeard = "Last Heard"
        case handheld = "Handheld Signal Check"
        case activity = "Activity History"
        case connection = "Connection Timeline"

        var symbol: String {
            switch self {
            case .lastHeard: "list.bullet"
            case .handheld: "waveform.path"
            case .activity: "chart.bar"
            case .connection: "clock"
            }
        }
    }

    @State private var page: Page
    typealias Reading = (calls: [PiStarCall]?, status: PiStarStatus?, reachable: Bool)
    private let read: (String) async -> Reading

    init(page: Page = .lastHeard, host: String? = nil,
         read: @escaping (String) async -> Reading = { await PiStarClient.shared.read(host: $0) }) {
        _page = State(initialValue: page)
        _host = State(initialValue: host.flatMap(PiStarClient.localAddress))
        self.read = read
    }

    private struct ConnectionEvent: Identifiable {
        let id = UUID()
        let time: Date
        let state: String
    }

    private struct TargetActivity: Identifiable {
        let id: String
        let count: Int
        let airtime: Double
    }

    private struct HourActivity: Identifiable {
        let id: Date
        let count: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 10 : 14) {
            if studio {
                HStack {
                    StudioToolHeading(title: "Digital Voice Hotspot", symbol: "antenna.radiowaves.left.and.right",
                                      subtitle: "Pi-Star · Local gateway")
                    Spacer()
                    StudioMapMetric(title: "calls this session", value: history.count, symbol: "waveform")
                    StudioStatus(label: connectionLabel, color: host == nil || reachable == nil ? .secondary : reachable == true ? .green : .orange)
                }
                .studioToolPanel(true)
            } else {
                Label("Digital Voice Hotspot", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.title2.bold())
            }
            HStack {
                TextField("Pi-Star local IPv4 address", text: $address)
                    .textFieldStyle(.roundedBorder).frame(width: 220)
                    .disabled(host != nil)
                    .onSubmit { if host == nil { connect() } }
                Button(host == nil ? "Connect" : "Disconnect") {
                    if host == nil { connect() }
                    else { host = nil }
                }
                .buttonStyle(.borderedProminent)
                .disabled(host == nil && PiStarClient.localAddress(address) == nil)
                if let ip = PiStarClient.localAddress(address), let url = URL(string: "http://\(ip)/") {
                    Link("Open Pi-Star Dashboard", destination: url)
                }
                Spacer()
                if studio {
                    if let lastCheck {
                        Text("Checked \(lastCheck.formatted(date: .omitted, time: .standard))")
                            .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                } else {
                    Text(connectionLabel).foregroundStyle(reachable == false && host != nil ? .orange : .secondary)
                }
            }
            if !address.isEmpty && PiStarClient.localAddress(address) == nil {
                Text("Enter a private local IPv4 address for your hotspot.").font(.caption).foregroundStyle(.orange)
            }
            statusStrip
            if studio {
                StudioToolTabs("Hotspot", selection: $page, items: Page.allCases, title: { $0.rawValue }, symbol: { $0.symbol })
                pageContent(page).studioToolPanel(true, padding: 0)
            } else {
                TabView(selection: $page) {
                    ForEach(Page.allCases, id: \.self) { item in
                        pageContent(item).tabItem { Label(item.rawValue, systemImage: item.symbol) }.tag(item)
                    }
                }
            }
        }
        .padding(studio ? 14 : 20)
        .frame(minWidth: 810, minHeight: 550)
        .task(id: host) {
            guard let host else { return }
            while !Task.isCancelled {
                let update = await read(host)
                guard !Task.isCancelled, self.host == host else { return }
                receive(calls: update.calls, status: update.status, reachable: update.reachable)
                do { try await Task.sleep(for: .seconds(5)) }
                catch { return }
            }
        }
        .studioToolWindow()
    }

    @ViewBuilder private func pageContent(_ item: Page) -> some View {
        switch item {
        case .lastHeard: lastHeard
        case .handheld: handheld
        case .activity: activity
        case .connection: connectionHistory
        }
    }

    private func connect() {
        guard let ip = PiStarClient.localAddress(address) else { return }
        address = ip
        status = nil
        reachable = nil
        feedAvailable = false
        lastCheck = nil
        calls = []
        history = [:]
        connectionEvents = []
        host = ip
    }

    private func receive(calls current: [PiStarCall]?, status: PiStarStatus?, reachable: Bool) {
        let now = Date.now
        if self.reachable != reachable || self.status?.networks != status?.networks
            || self.status?.reflector != status?.reflector || lastCheck == nil {
            let state = reachable ? status.map { dashboard in
                [ "Reachable", networkLabel(dashboard), dashboard.reflector ].compactMap { $0 }.joined(separator: " · ")
            } ?? "Reachable · network status unavailable"
                : "Pi-Star unreachable"
            connectionEvents.insert(ConnectionEvent(time: now, state: state), at: 0)
            if connectionEvents.count > 100 { connectionEvents.removeLast() }
        }
        self.reachable = reachable
        self.status = status
        lastCheck = now
        feedAvailable = current != nil
        if let current {
            var ids = Set<String>()
            calls = current.filter { ids.insert($0.id).inserted }
            for call in calls { history[call.id] = call }
            if history.count > 1_500 {
                let newest = history.values.sorted { $0.time_utc > $1.time_utc }.prefix(1_500)
                history = Dictionary(uniqueKeysWithValues: newest.map { ($0.id, $0) })
            }
        }
    }

    private var connectionLabel: String {
        guard host != nil else { return "Disconnected" }
        guard let reachable else { return "Connecting…" }
        return reachable ? "Pi-Star reachable" : "Pi-Star unreachable"
    }

    private var statusStrip: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let status {
                Text(networkLabel(status)).font(.callout.weight(.semibold))
                let details = [status.modes.isEmpty ? nil : "Modes: " + status.modes.joined(separator: ", "),
                               status.reflector.map { "D-STAR: " + $0 },
                               status.radio.isEmpty ? nil : status.radio.joined(separator: " · ")].compactMap { $0 }
                Text(details.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Gateway status unavailable").font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .studioInsetBackground(studio, opacity: 1, radius: 8)
    }

    private func networkLabel(_ status: PiStarStatus) -> String {
        status.networks.isEmpty ? "No gateway reported up" : "Gateways up: " + status.networks.joined(separator: ", ")
    }

    private var lastHeard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if host != nil, lastCheck != nil, !feedAvailable {
                Text("Last Heard is unavailable. Any rows below are from the previous successful poll.").foregroundStyle(.orange)
            } else if calls.isEmpty {
                Text("No calls reported yet.").foregroundStyle(.secondary)
            }
            Table(calls) {
                TableColumn("Time (UTC)", value: \.time_utc).width(min: 150, ideal: 175)
                TableColumn("Callsign", value: \.callsign)
                TableColumn("Mode", value: \.mode)
                TableColumn("Target", value: \.target)
                TableColumn("Source", value: \.src).width(min: 42, ideal: 55)
                TableColumn("Duration") { call in Text(call.duration ?? "—") }
                TableColumn("Loss") { call in Text(call.loss ?? "—") }
                TableColumn("BER") { call in Text(call.bit_error_rate ?? "—") }
                TableColumn("RSSI") { call in Text(call.rssi ?? "—") }
            }
            .studioDetailList(studio)
            .studioMapCanvas(studio)
        }
        .padding(10)
    }

    private var handheld: some View {
        let filter = callsign.trimmingCharacters(in: .whitespacesAndNewlines)
        let rf = history.values.filter { call in
            call.isRF && (filter.isEmpty || call.callsign.caseInsensitiveCompare(filter) == .orderedSame)
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                TextField("Your callsign (optional)", text: $callsign)
                    .textFieldStyle(.roundedBorder).frame(width: 230)
                Text("Compare transmissions received by the hotspot over RF. Charts use values reported by Pi-Star.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 14) {
                    signalChart("Bit error rate (%)", calls: rf, value: \.ber, color: .orange)
                    signalChart("Received signal (dBm)", calls: rf, value: \.signal,
                                color: studio ? StudioDeskColors.accent : .cyan)
                }
            }
            .padding(12)
        }
    }

    private func signalChart(_ title: String, calls: [PiStarCall], value: KeyPath<PiStarCall, Double?>, color: Color) -> some View {
        let samples = calls.compactMap { call -> (call: PiStarCall, time: Date, value: Double)? in
            guard let time = call.date, let value = call[keyPath: value] else { return nil }
            return (call, time, value)
        }.sorted { $0.time < $1.time }
        return GroupBox(title) {
            if samples.isEmpty {
                Text("No matching RF readings").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 150)
            } else {
                Chart(samples, id: \.call.id) { sample in
                    PointMark(x: .value("Time", sample.time), y: .value(title, sample.value)).foregroundStyle(color)
                }
                .frame(height: 175)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var activity: some View {
        let grouped = Dictionary(grouping: history.values.filter { !$0.target.isEmpty }) { "\($0.mode) · \($0.target)" }
        let rows: [TargetActivity] = grouped.map { key, calls in
            let airtime = calls.compactMap(\.seconds).reduce(0.0, +)
            return TargetActivity(id: key, count: calls.count, airtime: airtime)
        }
        let targets = rows.sorted { $0.count == $1.count ? $0.id < $1.id : $0.count > $1.count }
        let groupedHours = Dictionary(grouping: history.values.compactMap(\.date)) {
            Int($0.timeIntervalSince1970 / 3_600)
        }
        let hours: [HourActivity] = groupedHours.keys.sorted().suffix(24).map { hour in
            HourActivity(id: Date(timeIntervalSince1970: Double(hour) * 3_600), count: groupedHours[hour]?.count ?? 0)
        }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Calls observed this session. Pi-Star’s rolling feed can miss activity between polls.")
                .font(.caption).foregroundStyle(.secondary)
            if !hours.isEmpty {
                Chart(hours) { hour in
                    BarMark(x: .value("Hour", hour.id, unit: .hour), y: .value("Calls", hour.count))
                }
                .frame(height: 85)
            }
            Table(targets) {
                TableColumn("Mode and target", value: \TargetActivity.id)
                TableColumn("Calls") { item in Text(item.count.formatted()) }
                TableColumn("Reported airtime") { item in
                    Text(item.airtime.formatted(.number.precision(.fractionLength(1))) + " s")
                }
            }
            .studioDetailList(studio)
            .studioMapCanvas(studio)
        }
        .padding(10)
    }

    private var connectionHistory: some View {
        List(connectionEvents) { event in
            HStack {
                if studio {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundStyle(StudioDeskColors.highlight).accessibilityHidden(true)
                }
                Text(event.time.formatted(date: .abbreviated, time: .standard))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Text(event.state)
            }
        }
        .studioDetailList(studio)
        .padding(8)
    }
}
