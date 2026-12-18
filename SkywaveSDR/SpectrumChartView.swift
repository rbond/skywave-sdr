import PDFKit
import SwiftUI

struct SpectrumChartView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    enum Chart {
        case allocations
        case amateur

        var sourceURL: URL {
            switch self {
            case .allocations:
                URL(string: "https://www.ntia.gov/sites/default/files/2025-09/ntia-us-frequency-allocations.pdf")!
            case .amateur:
                URL(string: "https://www.arrl.org/files/file/Regulatory/Band%20Chart/Hambands4_Color_11x8_5.pdf")!
            }
        }

        var credit: String {
            switch self {
            case .allocations: "NTIA · September 2025 · Available offline"
            case .amateur: "ARRL · Loaded from arrl.org"
            }
        }

        var failureMessage: String {
            switch self {
            case .allocations: "The bundled NTIA chart could not be opened. You can view the original PDF online."
            case .amateur: "The chart could not be loaded from ARRL. Check your internet connection and try again."
            }
        }

        func data() async throws -> Data {
            switch self {
            case .allocations:
                guard let url = Bundle.main.url(forResource: "NTIA-US-Frequency-Allocations", withExtension: "pdf") else {
                    throw CocoaError(.fileNoSuchFile)
                }
                return try Data(contentsOf: url)
            case .amateur:
                let session = URLSession(configuration: .ephemeral)
                defer { session.finishTasksAndInvalidate() }
                let request = URLRequest(url: sourceURL, timeoutInterval: 25)
                let (data, response) = try await session.data(for: request)
                guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
                    throw URLError(.badServerResponse)
                }
                return data
            }
        }
    }

    let chart: Chart
    @State private var pdfView = PDFView()
    @State private var document: PDFDocument?
    @State private var loadFailed = false
    @State private var loadAttempt = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if studio {
                    StudioToolHeading(title: chart == .allocations ? "U.S. Allocations" : "ARRL Band Chart",
                                      symbol: "chart.bar.xaxis", subtitle: chart.credit)
                } else {
                    Text(chart.credit)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 8) {
                    Button { pdfView.zoomOut(nil) } label: { Image(systemName: "minus.magnifyingglass") }
                        .accessibilityLabel("Zoom Out")
                        .help("Zoom out")
                    Button { pdfView.autoScales = true } label: { Text("Fit Page") }
                        .help("Fit the chart to the window")
                    Button { pdfView.zoomIn(nil) } label: { Image(systemName: "plus.magnifyingglass") }
                        .accessibilityLabel("Zoom In")
                        .help("Zoom in")
                }
                .disabled(document == nil)
                .studioToolPanel(studio, padding: 5)
                Link(destination: chart.sourceURL) {
                    Label("Source PDF", systemImage: "arrow.up.right")
                }
                .help("Open the original PDF in your browser")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if let document {
                PDFChartCanvas(pdfView: pdfView, document: document)
                    .studioToolPanel(studio, padding: 1)
                    .padding(studio ? 10 : 0)
            } else if loadFailed {
                ContentUnavailableView {
                    Label("Chart Unavailable", systemImage: "doc.text.magnifyingglass")
                } description: {
                    Text(chart.failureMessage)
                } actions: {
                    if chart == .amateur {
                        Button("Try Again") {
                            loadFailed = false
                            loadAttempt += 1
                        }
                    }
                }
            } else {
                ProgressView("Loading chart…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 570, minHeight: 420)
        .studioToolWindow()
        .task(id: loadAttempt) {
            guard document == nil else { return }
            do {
                let data = try await chart.data()
                try Task.checkCancellation()
                guard let pdf = PDFDocument(data: data), pdf.pageCount > 0 else {
                    loadFailed = true
                    return
                }
                document = pdf
            } catch {
                if !Task.isCancelled { loadFailed = true }
            }
        }
    }
}

private struct PDFChartCanvas: NSViewRepresentable {
    let pdfView: PDFView
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        pdfView.displayMode = .singlePage
        pdfView.backgroundColor = .windowBackgroundColor
        pdfView.minScaleFactor = 0.05
        pdfView.maxScaleFactor = 12
        pdfView.document = document
        pdfView.autoScales = true
        return pdfView
    }

    func updateNSView(_ view: PDFView, context: Context) {}
}
