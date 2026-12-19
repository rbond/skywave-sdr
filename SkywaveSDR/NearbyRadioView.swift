import SwiftUI

struct NearbyRadioView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @ObservedObject var refresh: FCCIndexRefreshController
    @StateObject private var location: NearbyLocation
    @State private var place=""
    @State private var radius=25.0
    @State private var analogOnly=false
    @State private var results:[NearbyFrequency]=[]
    @State private var selection:Int64?
    @State private var searching=false
    @State private var status="Set a location, then search the FCC public safety index."
    @State private var source=""
    @State private var generation=UUID()

    init(session: RadioSession, refresh: FCCIndexRefreshController,
         location: NearbyLocation? = nil, initialSearch: NearbySearch? = nil) {
        self.session = session
        self.refresh = refresh
        _location = StateObject(wrappedValue: location ?? NearbyLocation())
        if let initialSearch {
            _results = State(initialValue: initialSearch.rows)
            _selection = State(initialValue: initialSearch.rows.first?.id)
            _source = State(initialValue: initialSearch.published)
            _status = State(initialValue: initialSearch.total == 1 ? "1 licensed candidate" : "\(initialSearch.total) licensed candidates")
        }
    }

    private var selected: NearbyFrequency? { results.first{$0.id==selection} }
    private var hasIndex: Bool { refresh.info != nil }
    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 8 : 12) {
            if studio {
                HStack {
                    StudioToolHeading(title: "Nearby Public Safety Radio", symbol: "antenna.radiowaves.left.and.right",
                                      subtitle: "U.S. FCC licenses · Local database")
                    Spacer()
                    if !results.isEmpty {
                        StudioMapMetric(title: results.count == 1 ? "result" : "results", value: results.count, symbol: "list.bullet")
                    }
                }
                .studioToolPanel(true)
            } else {
                Text("Nearby Public Safety Radio").font(.title2.bold())
                Text("FCC license candidates · local database · US coverage").foregroundStyle(.secondary)
            }
            refreshControls
            VStack(alignment: .leading, spacing: studio ? 6 : 12) {
                HStack {
                    Button("Use My Location") { location.useCurrent() }.disabled(location.busy || searching)
                    TextField("City, state or ZIP",text:$place).onSubmit { location.locate(place) }
                    Button("Find Place") { location.locate(place) }.disabled(location.busy || searching || place.isEmpty)
                }
                .disabled(!hasIndex)
                Text(location.fix?.label ?? location.status).font(.headline)
                if location.busy || location.fix != nil { Text(location.status).font(.caption).foregroundStyle(.secondary) }
                HStack {
                    Picker("Radius",selection:$radius) { ForEach([10.0,25,50,100],id:\.self) { Text("\(Int($0)) miles").tag($0) } }.frame(width:180)
                    Toggle("Analog candidates only",isOn:$analogOnly)
                    Spacer()
                    Button(searching ? "Searching…":"Search Nearby") { search() }
                        .buttonStyle(.borderedProminent).disabled(location.fix==nil || searching || location.busy)
                }
                .disabled(!hasIndex)
                Text("macOS supplies your location. Apple resolves place names. Frequency searches run inside this app; coordinates are not sent to the FCC.").font(.caption).foregroundStyle(.secondary)
            }
            .studioToolPanel(studio, padding: 8)
            if hasIndex { Text(status).font(.callout) }
            Table(results,selection:$selection) {
                TableColumn("Licensee",value:\.licensee).width(min:160,ideal:230)
                TableColumn("MHz",value:\.frequencyLabel).width(95)
                TableColumn("Miles") { Text(String(format:"%.1f",$0.miles)) }.width(50)
                TableColumn("City",value:\.city).width(min:90,ideal:120)
                TableColumn("Support",value:\.support).width(min:170,ideal:230)
                TableColumn("Callsign",value:\.callsign).width(90)
            }
            .frame(minHeight: studio ? 220 : 300)
            .studioDetailList(studio)
            .studioMapCanvas(studio)
            if let selected {
                VStack(alignment: .leading, spacing: studio ? 6 : 12) {
                    if studio {
                        StudioSectionHeader(title: "\(selected.callsign) · \(selected.frequencyLabel) MHz", symbol: "radio")
                    }
                    Text("\(selected.county), \(selected.state) · Service \(selected.service) · Class \(selected.stationClass) · Emissions: \(selected.emissions.isEmpty ? "not listed":selected.emissions)")
                        .font(.caption).textSelection(.enabled)
                    HStack {
                        if let url=selected.licenseURL { Link("View FCC License",destination:url) }
                        Spacer()
                        Button("Try Analog FM") { session.listen(selected.frequency,mode:selected.receiverMode) }
                            .disabled(!selected.canTryAnalog || session.scanning || session.radio.snapshot().devices.isEmpty)
                    }
                }
                .studioToolPanel(studio, padding: 8)
            }
            Text("A license is not proof of current dispatch use or reception. Digital/trunked entries require additional decoders; encryption status is unknown. Distance is to the licensed fixed site, not a coverage prediction.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(studio ? 14 : 20)
        .frame(minWidth: 1100, minHeight: 650)
        .onChange(of:location.fix) { _,_ in clear() }
        .onChange(of:radius) { _,_ in clear() }
        .onChange(of:analogOnly) { _,_ in clear() }
        .onChange(of: refresh.revision) { _, _ in
            let rerun = searching || !source.isEmpty
            clear()
            if rerun { search() }
        }
        .studioToolWindow()
    }

    private var refreshControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(source.isEmpty ? (refresh.info?.publication.label ?? "FCC database not installed") : source,
                      systemImage: "externaldrive")
                    .font(.callout)
                Spacer()
                if refresh.progress != nil {
                    Button(hasIndex ? "Cancel Refresh" : "Cancel Download", action: refresh.cancel)
                } else {
                    Button(hasIndex ? "Refresh FCC Database" : "Download FCC Database",
                           systemImage: hasIndex ? "arrow.clockwise" : "arrow.down.circle", action: refresh.start)
                        .buttonStyle(.borderedProminent)
                        .help("Download the FCC’s weekly archive and prepare it for offline search.")
                }
            }
            if let progress = refresh.progress {
                if let fraction = progress.fraction {
                    ProgressView(progress.text, value: fraction)
                } else {
                    ProgressView(progress.text).controlSize(.small)
                }
            } else if !refresh.status.isEmpty {
                Text(refresh.status).font(.caption).foregroundStyle(refresh.failed ? Color.orange : Color.secondary)
            } else {
                Text(hasIndex ? "Refresh downloads about 400 MiB from the FCC. You can keep searching while it runs."
                     : "Download about 400 MiB from the FCC to enable offline searches for nearby licensed frequencies.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .studioInsetBackground(studio, opacity: 0.25, radius: 8)
    }

    private func clear() {
        generation = UUID()
        results = []
        selection = nil
        source = ""
        searching = false
        status = "Choose Search Nearby to look up licensed frequencies."
    }
    private func search() {
        guard hasIndex, let fix=location.fix, !searching else { return }
        searching=true; selection=nil
        let token=UUID(); generation=token
        let distance=radius,onlyAnalog=analogOnly
        Task {
            do {
                let found=try await Task.detached(priority:.userInitiated) { try NearbyDatabase.query(location:fix,radius:distance,analogOnly:onlyAnalog) }.value
                if generation==token {
                    results=found.rows; source=found.published
                    if found.total == 0 { status = "No indexed fixed-site candidates in this radius. Try a wider radius." }
                    else if found.total == 1 { status = "1 licensed candidate" }
                    else { status = "\(found.total) licensed candidates · Showing the nearest \(found.rows.count)" }
                }
            } catch { if generation==token { status=error.localizedDescription } }
            if generation == token { searching = false }
        }
    }
}
