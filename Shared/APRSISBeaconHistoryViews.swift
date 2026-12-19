import MapKit
import SwiftUI
import UniformTypeIdentifiers

private struct APRSISBeaconExportDocument: FileDocument {
    static let gpxType = UTType(filenameExtension: "gpx", conformingTo: .xml)
        ?? UTType(importedAs: "com.topografix.gpx", conformingTo: .xml)
    static var readableContentTypes: [UTType] { [.plainText, .commaSeparatedText, .xml, gpxType] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

private enum APRSISBeaconExportFormat {
    case csv, tnc2, gpx
    var type: UTType {
        switch self {
        case .csv: .commaSeparatedText
        case .tnc2: .plainText
        case .gpx: APRSISBeaconExportDocument.gpxType
        }
    }
    var filename: String {
        switch self {
        case .csv: "Skywave-APRS-IS-beacon-history.csv"
        case .tnc2: "Skywave-APRS-IS-submitted-beacons.txt"
        case .gpx: "Skywave-APRS-IS-submitted-trail.gpx"
        }
    }
}

/// Sent positions retain outgoing provenance even when drawn over an offline basemap.
private extension APRSOfflineMapItem {
    init(sent record: APRSISBeaconRecord, trail positions: [APRSPosition] = []) {
        id = record.id.uuidString; position = record.position; symbol = record.symbol
        receivedVia = nil; trail = positions; isOld = false
        submittedBeacon = APRSSubmittedBeacon(source: record.source, position: record.position,
            symbol: record.symbol, submittedAt: record.updatedAt)
        submittedOnMac = false
    }
}

@MainActor struct APRSISBeaconHistoryView: View {
    @ObservedObject var store: APRSISBeaconHistoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var callsign: String
    @State private var outcome = Outcome.all
    @State private var visibleLimit = 100
    @State private var camera = MapCameraPosition.automatic
    @State private var mapSelection: String?
    @State private var showTrail = false
    @State private var exporting = false
    @State private var exportFormat = APRSISBeaconExportFormat.csv
    @State private var document = APRSISBeaconExportDocument(text: "")
    @State private var clearConfirmation = false
    @State private var resetConfirmation = false
    @State private var notice: String?
    @State private var issue: String?

    private enum Outcome: String, CaseIterable, Identifiable {
        case all = "All attempts", submitted = "Submitted", attention = "Not submitted / uncertain"
        var id: Self { self }
    }

    init(store: APRSISBeaconHistoryStore, currentCallsign: String? = nil) {
        self.store = store
        _callsign = State(initialValue: currentCallsign.flatMap { try? APRSISCallsign.normalized($0) } ?? "")
    }

    private var stationChoices: [String] {
        Array(Set(store.callsigns + (callsign.isEmpty ? [] : [callsign]))).sorted()
    }
    private var matching: [APRSISBeaconRecord] {
        store.filtered(callsign: callsign).filter { record in
            switch outcome {
            case .all: true
            case .submitted: record.status == .submitted
            case .attention: [.failed, .cancelled, .uncertain].contains(record.status)
            }
        }
    }
    private var submitted: [APRSISBeaconRecord] { matching.filter { $0.status == .submitted } }
    private var mapPoints: [APRSISBeaconRecord] { Array(submitted.prefix(200)) }
    private var trails: [[APRSISBeaconRecord]] { APRSISBeaconHistoryStore.trailSegments(mapPoints) }
    private var mapItems: [APRSOfflineMapItem] {
        let endings = Dictionary(uniqueKeysWithValues: trails.compactMap { segment in
            segment.last.map { ($0.id, segment.map(\.position)) }
        })
        return mapPoints.map { APRSOfflineMapItem(sent: $0, trail: endings[$0.id] ?? []) }
    }

    var body: some View {
        NavigationStack {
            Form {
                filters
                if let error = store.storageError {
                    Section("Storage") {
                        Text(error).font(.callout).foregroundStyle(.orange)
                        if store.needsReset {
                            Button("Replace Unreadable Sent History…") { resetConfirmation = true }
                                .disabled(!store.canClear)
                                .confirmationDialog("Replace unreadable sent history?", isPresented: $resetConfirmation, titleVisibility: .visible) {
                                    Button("Replace Unreadable History", role: .destructive) {
                                        do { try store.replaceUnreadableHistory(); issue = nil; notice = "Sent history can now be saved." }
                                        catch { issue = error.localizedDescription }
                                    }
                                } message: {
                                    Text("The unreadable saved archive will be replaced. Current temporary attempts are kept. Export them first if you want another copy. Received station history and messages are unaffected.")
                                }
                        }
                    }
                }
                if showTrail && !mapPoints.isEmpty { trailSection }
                exportSection
                Section("Beacon attempts · \(matching.count)") {
                    if matching.isEmpty {
                        ContentUnavailableView("No Matching Beacon Attempts", systemImage: "paperplane",
                            description: Text("New APRS-IS beacon attempts appear here. Choose All callsigns or another outcome to view earlier local history."))
                    }
                    ForEach(matching.prefix(visibleLimit)) { record in recordRow(record) }
                    if matching.count > visibleLimit {
                        Button("Show Older Attempts") { visibleLimit = min(500, visibleLimit + 100) }
                    }
                }
            }
            .formStyle(.grouped)
            .studioDetailPage("Sent Beacon History", symbol: "clock.arrow.circlepath", subtitle: "APRS-IS · Local submission records")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 620, idealWidth: 700, minHeight: 640, idealHeight: 800)
        #endif
        .onChange(of: callsign) { _, _ in resetMap() }
        .onChange(of: outcome) { _, _ in resetMap() }
        .onChange(of: mapPoints.map(\.id)) { _, ids in
            if ids.isEmpty { showTrail = false }
            if let mapSelection, !ids.contains(where: { $0.uuidString == mapSelection }) { self.mapSelection = nil }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: exportFormat.type,
                      defaultFilename: exportFormat.filename) { result in
            switch result {
            case .success(let url): notice = "Exported \(url.lastPathComponent)."
            case .failure(let error):
                let failure = error as NSError
                if failure.domain != NSCocoaErrorDomain || failure.code != NSUserCancelledError { issue = error.localizedDescription }
            }
        }

    }

    private var filters: some View {
        Section {
            Picker("Callsign / SSID", selection: $callsign) {
                Text("All callsigns").tag("")
                ForEach(stationChoices, id: \.self) { Text($0).tag($0) }
            }.pickerStyle(.menu)
            Picker("Outcome", selection: $outcome) {
                ForEach(Outcome.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.menu)
            Toggle("Show Submitted Trail", isOn: $showTrail).disabled(submitted.isEmpty)
            Text("\(store.records.count)/500 retained local attempts. Submitted means handed to APRS-IS; another station's reception is not confirmed.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var trailSection: some View {
        Section {
            APRSOfflineMapContainer(camera: $camera, selection: $mapSelection,
                items: mapItems) {
                Map(position: $camera) {
                    ForEach(Array(trails.enumerated()), id: \.offset) { _, segment in
                        if segment.count > 1 {
                            MapPolyline(coordinates: segment.map { .init(latitude: $0.position.latitude, longitude: $0.position.longitude) })
                                .stroke(.blue.opacity(0.65), lineWidth: 2)
                        }
                    }
                    ForEach(mapPoints) { record in
                        Annotation(record.source, coordinate: .init(latitude: record.position.latitude, longitude: record.position.longitude)) {
                            APRSMapSelectionButton(selection: $mapSelection, id: record.id.uuidString,
                                title: record.source + " · " + record.updatedAt.formatted(date: .omitted, time: .shortened)) {
                                APRSStationMapIcon(symbol: record.symbol, isSelected: mapSelection == record.id.uuidString)
                            }
                        }.annotationTitles(.hidden)
                    }
                }
            }.frame(height: 270)
            Button("Fit Submitted Positions", systemImage: "arrow.up.left.and.arrow.down.right") {
                if let region = APRSMapNavigation.region(fitting: mapPoints.map { .init(id: $0.id.uuidString, position: $0.position) }) {
                    camera = .region(region)
                }
            }
            Text("Latest \(mapPoints.count) submitted positions in this selection. Lines join submitted points; the path between them and reception are unconfirmed. Gaps over an hour start another segment.")
                .font(.caption).foregroundStyle(.secondary)
            if let selected = mapPoints.first(where: { $0.id.uuidString == mapSelection }) { positionDetails(selected) }
        } header: { Text("Your submitted trail") }
    }

    private var exportSection: some View {
        Section("Export & storage") {
            Button("Export Attempt History as CSV…") { beginExport(.csv) }.disabled(matching.isEmpty)
            Button("Export Submitted Packets as TNC2…") { beginExport(.tnc2) }
                .disabled(!submitted.contains { $0.tnc2 != nil })
            Button("Export Submitted Trail as GPX…") { beginExport(.gpx) }.disabled(submitted.isEmpty)
            Text("Exports use all matching retained attempts, including older rows. TNC2 contains complete successful packets; GPX contains submitted positions only. Exporting sends nothing to APRS-IS.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Clear Sent Beacon History…", role: .destructive) { clearConfirmation = true }
                .disabled(store.records.isEmpty || !store.canClear)
                .confirmationDialog("Clear sent beacon history?", isPresented: $clearConfirmation, titleVisibility: .visible) {
                    Button("Clear Sent Beacon History", role: .destructive) {
                        do { try store.clear(); mapSelection = nil; notice = "Sent beacon history cleared."; issue = nil }
                        catch { issue = error.localizedDescription }
                    }
                } message: {
                    Text("Clears this device's outgoing beacon log and saved outgoing marker. Received station history, messages and radio settings are kept. New beacon attempts will create new entries.")
                }
            if !store.canClear { Text("Wait for the current beacon attempt to finish before clearing.").font(.caption).foregroundStyle(.secondary) }
            if let notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
            if let issue { Text(issue).font(.callout).foregroundStyle(.orange) }
        }
    }

    private func recordRow(_ record: APRSISBeaconRecord) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    recordIdentity(record)
                    recordTimestamp(record)
                }.fixedSize(horizontal: true, vertical: true)
                VStack(alignment: .leading, spacing: 6) {
                    recordIdentity(record)
                    recordTimestamp(record)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(record.origin.label).font(.caption).foregroundStyle(.secondary)
            Text(String(format: "%.6f, %.6f", locale: Locale(identifier: "en_US_POSIX"), record.position.latitude, record.position.longitude))
                .font(.caption.monospaced()).textSelection(.enabled)
            if let comment = record.comment, !comment.isEmpty { Text(comment).font(.callout).textSelection(.enabled) }
            if let detail = record.detail { Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            DisclosureGroup("Packet & position details") { positionDetails(record) }
        }.padding(.vertical, 4)
    }

    private func recordIdentity(_ record: APRSISBeaconRecord) -> some View {
        HStack(alignment: .top, spacing: 10) {
            APRSActivitySymbol(symbol: record.symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(record.source).font(.headline)
                Text(record.status.label).font(.callout.weight(.semibold))
                    .foregroundStyle(record.status == .submitted ? Color.green : record.status == .uncertain || record.status == .failed ? .orange : .secondary)
            }.fixedSize(horizontal: false, vertical: true)
        }
    }

    private func recordTimestamp(_ record: APRSISBeaconRecord) -> some View {
        Text(record.createdAt, format: .dateTime.month().day().hour().minute().second())
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func positionDetails(_ record: APRSISBeaconRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(record.source) · \(record.status.label)").font(.callout.weight(.semibold))
            Text(record.positionSource.label).font(.caption).foregroundStyle(.secondary)
            Text("Attempt: \(record.createdAt.formatted())").font(.caption)
            if record.updatedAt != record.createdAt { Text("Updated: \(record.updatedAt.formatted())").font(.caption) }
            if let tnc2 = record.tnc2 { Text(tnc2).font(.caption.monospaced()).textSelection(.enabled) }
            else { Text("The complete earlier packet and comment were not retained.").font(.caption).foregroundStyle(.secondary) }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func resetMap() { mapSelection = nil; camera = .automatic; visibleLimit = 100 }
    private func beginExport(_ format: APRSISBeaconExportFormat) {
        let snapshot = matching
        switch format {
        case .csv: document = .init(text: APRSISBeaconHistoryStore.csv(snapshot))
        case .tnc2: document = .init(text: APRSISBeaconHistoryStore.tnc2(snapshot))
        case .gpx: document = .init(text: APRSISBeaconHistoryStore.gpx(snapshot))
        }
        exportFormat = format; issue = nil; notice = nil; exporting = true
    }
}
