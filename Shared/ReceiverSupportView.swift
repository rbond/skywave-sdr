import PDFKit
import SwiftUI

/// Reference material only. Expanding Support never opens a radio connection.
struct ReceiverSupportView: View {
    @Environment(\.studioMapDetail) private var studio
    let radios: [RadioSetupRadio]
    @State private var expanded = false
    @State private var manual: ReceiverSupportResource?

    init(radio: RadioSetupRadio) { radios = [radio] }
    init(radios: [RadioSetupRadio], expanded: Bool = false) {
        self.radios = radios
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(radios, id: \.self) { radio in
                    VStack(alignment: .leading, spacing: 12) {
                        if radios.count > 1 { Text(radio.title).font(.headline) }
                        ForEach(radio.supportResources) { resource in
                            VStack(alignment: .leading, spacing: 4) {
                                if resource.localURL != nil {
                                    Button { manual = resource } label: {
                                        Label(resource.title, systemImage: "doc.text")
                                    }
                                    .buttonStyle(.borderless)
                                } else {
                                    Link(destination: resource.url) {
                                        Label(resource.title, systemImage: "arrow.up.right.square")
                                    }
                                }
                                Text(resource.localURL == nil ? resource.detail : "\(resource.detail) · Available offline")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: studio ? .infinity : nil, alignment: .leading)
                            .studioDetailPanel(studio, padding: 9)
                        }
                        Text(radio.supportNote)
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
        } label: {
            Label("Support", systemImage: "questionmark.circle")
        }
        .sheet(item: $manual) { ReceiverSupportManualView(resource: $0) }
    }
}

struct ReceiverSupportResource: Identifiable {
    let title: String
    let detail: String
    let url: URL
    var pdfName: String? = nil
    var id: String { url.absoluteString }

    var localURL: URL? {
        guard let pdfName else { return nil }
        return Bundle.main.url(forResource: pdfName, withExtension: "pdf", subdirectory: "ReceiverSupportDocuments")
            ?? Bundle.main.url(forResource: pdfName, withExtension: "pdf")
    }
}

extension RadioSetupRadio {
    var supportResources: [ReceiverSupportResource] {
        switch self {
        case .kenwood:
            [
                .init(title: "TH-D74A/E User Manual", detail: "Full operating instructions and menu reference · PDF",
                      url: URL(string: "https://manuals.jvckenwood.com/download/files/B5A-1253-00_04.pdf")!,
                      pdfName: "Kenwood-TH-D74A-E-User-Manual"),
                .init(title: "TH-D74A/E Operating Tips", detail: "In-depth guide to APRS, D-STAR and USB audio · PDF",
                      url: URL(string: "https://www2.jvckenwood.com/i/products/info/amateur/pdf/TH-D74AE_IDM.pdf")!,
                      pdfName: "Kenwood-TH-D74A-E-Operating-Tips")
            ]
        case .radtel:
            [
                .init(title: "Ferrite website", detail: "Firmware information, releases and project support.",
                      url: URL(string: "https://ferritefw.dev/")!),
                .init(title: "Ferrite User Guide", detail: "Radio menus, APRS, Bluetooth and cable setup.",
                      url: URL(string: "https://ferritefw.dev/manual/")!),
                .init(title: "Connect radio in browser", detail: "Open Ferrite Console, choose Cable, then select the radio’s serial port.",
                      url: URL(string: "https://console.ferritefw.dev/")!)
            ]
        case .rtlSDR:
            [
                .init(title: "RTL-SDR Quick Start & Troubleshooting", detail: "External setup reference, including a brief macOS section.",
                      url: URL(string: "https://www.rtl-sdr.com/rtl-sdr-quick-start-guide/")!),
                .init(title: "RTL-SDR FAQ & Hardware Information", detail: "Receiver basics, antennas and model differences.",
                      url: URL(string: "https://www.rtl-sdr.com/about-rtl-sdr/")!)
            ]
        case .sdrplay:
            [
                .init(title: "SDRplay Support & Troubleshooting", detail: "Receiver detection, USB connections and manufacturer support.",
                      url: URL(string: "https://sdrplay.com/support/")!),
                .init(title: "SDRplay Hardware API / macOS Downloads", detail: "The separately installed Hardware API used by Skywave’s RSP2pro integration.",
                      url: URL(string: "https://sdrplay.com/hardware-api/")!)
            ]
        }
    }

    var supportNote: String {
        switch self {
        case .kenwood:
            supportResources.allSatisfy { $0.localURL != nil }
                ? "The Kenwood manuals are included for offline reading. Source PDF opens the original document on Kenwood’s website."
                : "The Kenwood manuals open from Kenwood’s website when a local PDF is unavailable."
        case .radtel:
            #if os(macOS)
            "For browser USB serial, use Chrome or Edge. Disconnect Skywave’s session on that port before connecting Console. Opening this link does not transfer the connection."
            #else
            "Browser USB serial requires a desktop computer with a supported browser such as Chrome or Edge. Safari on iPhone cannot connect to the radio’s USB cable; the website and guide remain available here."
            #endif
        case .rtlSDR:
            "Skywave on Mac includes its RTL-SDR driver. The external Quick Start also describes other apps and Windows setup; those installation steps are not required for Skywave. iPhone uses the receiver through the Mac."
        case .sdrplay:
            "These resources cover the RSP2/RSP2pro. Install the Hardware API version required by your Skywave release on the Mac. iPhone uses the receiver through the Mac."
        }
    }
}

struct ReceiverSupportManualView: View {
    let resource: ReceiverSupportResource
    @Environment(\.dismiss) private var dismiss
    @State private var document: PDFDocument?

    init(resource: ReceiverSupportResource) {
        self.resource = resource
        _document = State(initialValue: resource.localURL.flatMap { PDFDocument(url: $0) })
    }

    var body: some View {
        NavigationStack {
            Group {
                if let document {
                    ReceiverSupportPDFCanvas(document: document)
                } else {
                    ContentUnavailableView("Manual Unavailable", systemImage: "doc.text",
                        description: Text("The local PDF could not be opened. Use Source PDF to read the original on Kenwood’s website."))
                }
            }
            .studioDetailPage(resource.title, symbol: "book", subtitle: "Kenwood TH-D74 · Offline manual")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .automatic) {
                    Link(destination: resource.url) { Label("Source PDF", systemImage: "arrow.up.right.square") }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 680, idealWidth: 850, minHeight: 560, idealHeight: 720)
        #endif
    }
}

#if os(macOS)
private typealias ReceiverSupportPDFRepresentable = NSViewRepresentable
#else
private typealias ReceiverSupportPDFRepresentable = UIViewRepresentable
#endif

private struct ReceiverSupportPDFCanvas: ReceiverSupportPDFRepresentable {
    let document: PDFDocument

    private func makePDFView() -> PDFView {
        let view = PDFView()
        view.document = document
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.autoScales = true
        return view
    }

    #if os(macOS)
    func makeNSView(context: Context) -> PDFView { makePDFView() }
    func updateNSView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
    }
    #else
    func makeUIView(context: Context) -> PDFView { makePDFView() }
    func updateUIView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
    }
    #endif
}
