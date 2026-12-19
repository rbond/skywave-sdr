import AppKit
import CoreText
import PDFKit
import SwiftUI
@testable import SkywaveSDR

@MainActor func checkGuides(_ session: RadioSession, _ root: URL) async throws {
    try await checkEmergencyCharts(root)
    try await checkLocalGuide(session, root)
    try await checkFieldGuide(root)
    try await checkNewsFeeds()
}

@MainActor private func checkEmergencyCharts(_ root: URL) async throws {
    let url = root.appendingPathComponent("guide-charts.json")
    let store = EmergencyFrequencyStore(url: url)
    let entry = EmergencyFrequencyEntry("146.520 MHz", "Sample entry for a local listening plan")
    try store.save(entry, in: .listening)
    let before = try Data(contentsOf: url)
    for (chart, name) in [(EmergencyFrequencyChart.emergency, "emergency"), (.listening, "emergency-listening"),
                          (.hf, "emergency-hf")] {
        try await render(EmergencyFrequenciesView(store: store, chart: chart), name,
                         width: 890, height: 665, compare: true, rootWindow: true)
    }
    for (item, name) in [(Optional<EmergencyFrequencyEntry>.none, "emergency-add"), (entry, "emergency-edit")] {
        let edit = EmergencyFrequencyEdit(chart: .listening, entry: item)
        let view = EmergencyFrequencyEditor(edit: edit, store: store) { preconditionFailure("Unexpected frequency save") }
        try await render(view, name, width: 490, height: 420, compare: true)
    }
    guard try Data(contentsOf: url) == before, store.loadError == nil else {
        throw RadioError.message("A layout change modified the offline frequency reference")
    }
}

@MainActor private func checkLocalGuide(_ session: RadioSession, _ root: URL) async throws {
    let fm = session.results, am = session.amResults
    defer { session.results = fm; session.amResults = am }
    session.results = [
        FMScanResult(id: 94_900_000, margin: 27, pilot: true, rds: RDSInfo(station: "The Bull", text: "Country")),
        FMScanResult(id: 99_700_000, margin: 22, pilot: true, rds: RDSInfo(station: "Local FM", text: "Pop"))
    ]
    session.amResults = [FMScanResult(id: 750_000, margin: 20, pilot: false, rds: RDSInfo())]
    let noIndex = FCCIndexRefreshController(info: nil)
    for (source, name) in [(LocalListeningGuideView.Source.receiver, "listening-guide"),
                           (.presets, "listening-presets"), (.licensed, "listening-install")] {
        try await render(LocalListeningGuideView(session: session, refresh: noIndex, source: source),
                         name, width: 880, height: 620, compare: true, rootWindow: true)
    }
    guard let publication = FCCIndexPublication("File Creation Date: Sun Oct 4 10:00:00 UTC 2026") else {
        throw RadioError.message("Invalid offline guide fixture")
    }
    let rows = [
        NearbyFrequency(id: 1, callsign: "DEMO1", licensee: "Sample City Public Works", service: "PW",
            city: "Sample City", county: "Example", state: "GA", frequency: 155_175_000,
            emissions: "11K2F3E", stationClass: "FB", support: "Analog FM licensed — unverified",
            expires: "", updated: "", licenseID: "0", miles: 3.5),
        NearbyFrequency(id: 2, callsign: "DEMO2", licensee: "Example County Transit", service: "PW",
            city: "Hilltop", county: "Example", state: "GA", frequency: 453_250_000,
            emissions: "8K10F1E", stationClass: "FB", support: "Digital voice",
            expires: "", updated: "", licenseID: "1", miles: 8.1)
    ]
    let info = FCCIndexInfo(url: root.appendingPathComponent("guide-fcc.sqlite"), publication: publication,
                            count: rows.count, etag: nil, lastModified: nil)
    let location = NearbyLocation()
    let result = NearbySearch(rows: rows, total: rows.count, published: "Example FCC license data")
    try await render(LocalListeningGuideView(session: session, refresh: FCCIndexRefreshController(info: info),
                                            source: .licensed, location: location, initialSearch: result),
                     "listening-licensed", width: 890, height: 580, compare: true, rootWindow: true)
    guard !location.busy, location.fix == nil, session.results.map(\.id) == [94_900_000, 99_700_000],
          session.amResults.map(\.id) == [750_000] else {
        throw RadioError.message("The listening guide requested a location or changed scan results")
    }
}

@MainActor private func checkFieldGuide(_ root: URL) async throws {
    let store = AuxiliaryGuideStore(directory: root.appendingPathComponent("auxfog"))
    try await render(AuxiliaryGuideView(store: store), "auxfog", width: 890, height: 595,
                     compare: true, rootWindow: true)
    // Exercise real PDFKit pages, text search, bookmarks and outlines without a download.
    let bytes = NSMutableData()
    var bounds = CGRect(x: 0, y: 0, width: 440, height: 580)
    guard let consumer = CGDataConsumer(data: bytes),
          let context = CGContext(consumer: consumer, mediaBox: &bounds, nil) else {
        throw RadioError.message("Could not create sample field guide")
    }
    let pages = ["Field communications", "Local channel notes", "Field antennas"]
    for (index, title) in pages.enumerated() {
        context.beginPDFPage(nil)
        // The viewer deliberately zooms in to test that switching layouts keeps
        // its scale. Keep the sample text inside the visible part of the page.
        func label(_ text: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight = .regular) {
            context.textPosition = CGPoint(x: 102, y: y)
            let line = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)])
            CTLineDraw(CTLineCreateWithAttributedString(line), context)
        }
        context.setFillColor(CGColor(red: 0.09, green: 0.30, blue: 0.52, alpha: 1))
        context.fill(CGRect(x: 102, y: 461, width: 236, height: 2))
        label("SAMPLE DOCUMENT     /     0\(index + 1)", y: 475, size: 9, weight: .semibold)
        label(title, y: 428, size: 18, weight: .bold)
        context.setFillColor(CGColor(gray: 0.2, alpha: 1))
        label("Reader practice", y: 390, size: 13, weight: .semibold)
        label("Use the sidebar to find a page or return", y: 368, size: 11)
        label("to a saved bookmark. Use Fit to see the", y: 351, size: 11)
        label("whole page.", y: 334, size: 11)
        context.endPDFPage()
    }
    context.closePDF()
    guard let pdf = PDFDocument(data: bytes as Data) else { throw RadioError.message("Invalid sample PDF") }
    let outline = PDFOutline()
    for (index, title) in pages.enumerated() {
        let item = PDFOutline()
        item.label = title
        item.destination = PDFDestination(page: pdf.page(at: index)!, at: CGPoint(x: 0, y: 570))
        outline.insertChild(item, at: index)
    }
    pdf.outlineRoot = outline
    guard let data = pdf.dataRepresentation() else { throw RadioError.message("Could not embed guide contents") }
    try store.install(data, origin: .imported)
    try store.bookmark(page: 1, title: "Local channel notes")
    let bookmarks = store.reading.bookmarks
    let document = store.document
    let hits = try AuxiliaryGuideSearch.pages(data: data, query: "field")
    guard hits.map(\.page) == [0, 2] else { throw RadioError.message("Sample PDF search failed") }
    for (query, name) in [("", "manual-auxfog"), ("field", "manual-auxfog-search")] {
        try await render(AuxiliaryGuideView(store: store, query: query), name,
                         width: 980, height: 730, compare: true, rootWindow: true)
        guard store.document === document, store.reading.bookmarks == bookmarks, store.data == data, !store.busy else {
            throw RadioError.message("Switching layouts changed the offline PDF or bookmarks")
        }
    }
}

@MainActor private func checkNewsFeeds() async throws {
    let checkMain = Fixtures.checkFrame
    defer { Fixtures.checkFrame = checkMain }
    for (source, name, offline, hasCache) in [(RadioNewsSource.fcc, "fcc-news", false, false),
                                             (.arrl, "arrl-news", false, false),
                                             (.fcc, "fcc-news-cached", true, true),
                                             (.arrl, "arrl-news-unavailable", true, false)] {
        let titles = source == .fcc ? ["Broadcast licensing notices", "Public comment schedule", "Spectrum filings"]
                                    : ["Local radio club field day", "On the air this weekend", "Antenna workshop"]
        let now = Date()
        let items = titles.enumerated().map { index, title in
            RadioNewsItem(title: title, excerpt: "Sample headline for the offline \(source.title) preview.",
                          url: source.siteURL.appendingPathComponent("sample-\(index)"),
                          published: now.addingTimeInterval(-86_400 * Double(index)))
        }
        let sample = RadioNewsSnapshot(items: items, refreshed: now)
        var reads = 0, requests = 0
        let view = RadioNewsView(source: source, cached: { requested in
            precondition(requested == source)
            reads += 1
            return hasCache ? sample : nil
        }, fetch: { requested in
            precondition(requested == source)
            requests += 1
            if offline { throw URLError(.notConnectedToInternet) }
            return sample
        })
        Fixtures.checkFrame = {
            try checkMain()
            guard reads == 1, requests == 1 else {
                throw RadioError.message("A layout change reloaded \(source.title)")
            }
        }
        try await render(view, name, width: 670, height: 585, compare: true, rootWindow: true)
    }
}
