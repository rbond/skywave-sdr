import SwiftUI

struct CellularExplorerView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @StateObject private var licenses: CellularLicenseDirectory

    init(session: RadioSession, directory: CellularLicenseDirectory? = nil) {
        self.session = session
        _licenses = StateObject(wrappedValue: directory ?? CellularLicenseDirectory())
    }
    @StateObject private var location = NearbyLocation()
    @State private var band = CellularBand.low600
    @State private var receiver = ServiceReceiverChoice()
    @State private var antenna = ReceiverAntenna.a
    @State private var repeating = true
    @State private var query = ""
    @State private var candidateFIPS: String?
    @State private var areaFIPS: String?
    @State private var locating = false
    @State private var locationMessage = ""

    private var sweeping: Bool { session.activeBand == .cellular }
    private var selectedReceiver: RadioDevice? {
        session.receiverForCellularSweep(band, requestedID: receiver.requestedID, antenna: antenna)
    }
    private var candidate: CellularCounty? { licenses.matches.first { $0.fips == candidateFIPS } }

    var body: some View {
        let sweeps = session.cellularSweeps.filter { $0.band == band }
        let latest = sweeps.first
        let area = licenses.saved.first { $0.county.fips == areaFIPS }
        let segments = area?.downlinks(in: band) ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if studio {
                    HStack {
                        StudioToolHeading(title: "Cellular Explorer", symbol: "cellularbars",
                                          subtitle: "U.S. downlink spectrum and published licenses")
                        Spacer()
                        StudioStatus(label: sweeping ? "Sweeping" : "Idle", color: sweeping ? .green : .secondary)
                        StudioMapMetric(title: sweeps.count == 1 ? "sweep" : "sweeps",
                                        value: sweeps.count, symbol: "waveform")
                    }
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Cellular Explorer", systemImage: "cellularbars").font(.title2.bold())
                        Text("Sweep U.S. cellular downlink frequencies and compare what your antenna hears with published licenses.")
                            .foregroundStyle(.secondary)
                    }
                }
                sweepControls.studioToolPanel(studio, padding: 12)
                sweepCharts(latest: latest, sweeps: sweeps, segments: segments)
                    .studioToolPanel(studio, padding: 12)
                areaControls.studioToolPanel(studio, padding: 12)
                if let area {
                    licenseDetails(area, segments: segments, latest: latest)
                        .studioToolPanel(studio, padding: 12)
                }
            }
            .padding(studio ? 14 : 20)
        }
        .frame(minWidth: 730, minHeight: 550)
        .studioToolWindow()
        .onAppear {
            if areaFIPS == nil { areaFIPS = licenses.saved.first?.county.fips }
            antenna = session.selectedAntenna == .highZ ? .a : session.selectedAntenna
        }
        .onDisappear {
            session.stopCellularSweep()
            licenses.cancel()
            locating = false
        }
        .onChange(of: licenses.matches) { _, matches in
            candidateFIPS = matches.count == 1 ? matches.first?.fips : nil
        }
        .onChange(of: location.busy) { _, busy in
            guard locating, !busy else { return }
            locating = false
            if let countyQuery = location.fix?.countyQuery {
                query = countyQuery
                licenses.search(countyQuery)
            } else {
                locationMessage = location.fix == nil ? location.status : "Couldn’t identify a U.S. county. Enter its name and state."
            }
        }
    }

    private var sweepControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Band", selection: $band) {
                    ForEach(CellularBand.allCases) { band in Text(band.rawValue).tag(band) }
                }
                .pickerStyle(.segmented)
                .disabled(sweeping)
                Toggle("Repeat sweeps", isOn: $repeating).disabled(sweeping)
            }
            HStack {
                ServiceReceiverPicker(session: session, choice: $receiver,
                                      assigned: sweeping ? session.assignedReceiver : nil) {
                    band.supports($0, antenna: antenna)
                }
                .disabled(sweeping)
                if receiver.showsSDRplayInput(in: session, assigned: sweeping ? session.assignedReceiver : nil,
                                              candidate: selectedReceiver) {
                    SDRplayAntennaPicker(antenna: $antenna).disabled(sweeping)
                }
                Spacer()
                if sweeping {
                    Button("Stop Sweep", action: session.stopCellularSweep)
                } else {
                    Button("Start Sweep", action: startSweep)
                        .buttonStyle(.borderedProminent)
                        .disabled(session.scanning || selectedReceiver == nil)
                }
            }
            if sweeping {
                ProgressView(value: session.cellularProgress)
            }
            Text(sweepStatus).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var sweepStatus: String {
        if sweeping { return session.cellularStatus }
        if selectedReceiver == nil {
            return band == .pcs ? "Connect an SDRplay RSP2pro to sweep 1900 MHz PCS." : "Connect a compatible SDR to start a sweep."
        }
        if session.scanning { return "Another Skywave scan is running." }
        return session.cellularSweeps.first?.band == band || session.cellularSweeps.isEmpty ? session.cellularStatus : "Ready to sweep."
    }

    private func startSweep() {
        let band = band
        let antenna = antenna
        let repeating = repeating
        receiver.run(on: selectedReceiver, session: session) { id in
            session.startCellularSweep(band, repeating: repeating, receiverID: id, antenna: antenna)
        }
    }

    private func sweepCharts(latest: CellularSpectrum?, sweeps: [CellularSpectrum],
                             segments: [CellularLicenseSegment]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Measured spectrum").font(.headline)
                Spacer()
                if let latest {
                    Text(String(format: "Last sweep %@ · %.1f s", latest.capturedAt.formatted(date: .omitted, time: .standard), latest.duration))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            SpectrumView(bins: latest?.plot ?? [])
                .frame(height: 148)
                .overlay {
                    if latest == nil { Text("Waiting for a completed sweep").foregroundStyle(.white.opacity(0.7)) }
                }
                .accessibilityLabel("Measured spectrum")
            frequencyAxis
            if !segments.isEmpty {
                Canvas { context, size in
                    for segment in segments {
                        let left = band.position(segment.range.lowerBound) * size.width
                        let right = band.position(segment.range.upperBound) * size.width
                        let rect = CGRect(x: left, y: 0, width: max(0, right - left - 1), height: size.height)
                        context.fill(Path(rect), with: .color(color(for: segment.record.operatorID)))
                    }
                }
                .frame(height: 8)
                .accessibilityLabel("County license reference strip")
            }
            Text("Sweep history · newest at top").font(.caption.weight(.medium))
            WaterfallView(rows: sweeps.map(\.plot), historyDepth: CellularSpectrum.historyDepth)
                .frame(height: 112)
                .accessibilityLabel("Waterfall of completed cellular band sweeps")
            Text("Each waterfall row is one sweep stitched from several retunes. Power is relative to your receiver and antenna. The 700 MHz scan window includes gaps between allocations.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var frequencyAxis: some View {
        HStack {
            Text(mhz(band.downlink.lowerBound))
            Spacer()
            Text(mhz(band.downlink.lowerBound + band.width / 2))
            Spacer()
            Text(mhz(band.downlink.upperBound) + " MHz")
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
    }

    private var areaControls: some View {
        GroupBox("County License Reference") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Find a U.S. county or parish and save its license records for offline use.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    TextField("Orleans Parish, LA or 22071", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(search)
                    Button("Find Area", action: search)
                        .disabled(licenses.busy || locating || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Use My Location") {
                        locationMessage = ""
                        location.fix = nil
                        locating = true
                        location.useCurrent()
                        if !location.busy {
                            locating = false
                            locationMessage = location.status
                        }
                    }
                    .disabled(licenses.busy || location.busy || locating)
                }
                if !licenses.matches.isEmpty {
                    HStack {
                        Picker("Area to download", selection: $candidateFIPS) {
                            Text("Choose an area").tag(nil as String?)
                            ForEach(licenses.matches) { county in Text(county.label).tag(Optional(county.fips)) }
                        }
                        Button("Download for This Area") {
                            if let candidate {
                                licenses.download(candidate) { fips in areaFIPS = fips }
                            }
                        }
                        .disabled(candidate == nil || licenses.busy || locating)
                    }
                }
                if !licenses.saved.isEmpty {
                    Picker("Downloaded areas", selection: $areaFIPS) {
                        Text("Hide license overlay").tag(nil as String?)
                        ForEach(licenses.saved, id: \.county.fips) { area in
                            Text(area.county.label).tag(Optional(area.county.fips))
                        }
                    }
                }
                let status = locating ? location.status : locationMessage.isEmpty ? licenses.status : locationMessage
                if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
                HStack(spacing: 4) {
                    Text("FCC-derived reference compiled by")
                    Link("carrierdepth.com", destination: URL(string: "https://carrierdepth.com/api")!)
                    Text("·")
                    Link("CC BY 4.0", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                }
                .font(.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func search() {
        guard !locating, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        locationMessage = ""
        licenses.search(query)
    }

    private func licenseDetails(_ area: CellularLicenseSnapshot, segments: [CellularLicenseSegment],
                                latest: CellularSpectrum?) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("\(area.county.label) · \(band.rawValue) license reference").font(.headline)
            Text("Data as of \(area.generated). Coverage can vary within the county. Peak power shows energy measured in the block. Identifying the transmitter would require a separate measurement.")
                .font(.caption).foregroundStyle(.secondary)
            if segments.isEmpty {
                Text("The downloaded reference has no listed downlink blocks in this window.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(segments) { segment in
                Divider()
                HStack(spacing: 12) {
                    Circle().fill(color(for: segment.record.operatorID)).frame(width: 8, height: 8)
                    Text("\(mhz(segment.range.lowerBound))–\(mhz(segment.range.upperBound)) MHz")
                        .font(.callout.monospacedDigit()).frame(width: 153, alignment: .leading)
                    VStack(alignment: .leading) {
                        Text(segment.record.holder).font(.callout.weight(.medium))
                        Text(recordDetail(segment.record)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let peak = latest?.peak(in: segment.range) {
                        Text(String(format: "%.1f dBFS peak", peak)).font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func recordDetail(_ record: CellularLicenseSnapshot.Block) -> String {
        var parts = [record.kind.capitalized]
        if record.licensee != record.holder { parts.append(record.licensee) }
        parts += record.callSigns
        return parts.joined(separator: " · ")
    }

    private func mhz(_ hz: UInt32) -> String { String(format: "%.3f", Double(hz) / 1e6) }

    private func color(for operatorID: String) -> Color {
        switch operatorID {
        case "vz": .red
        case "att": .cyan
        case "tmo": .pink
        case "dish": .orange
        case "spacex": .purple
        default: .gray
        }
    }
}
