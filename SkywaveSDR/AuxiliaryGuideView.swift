import SwiftUI
import Combine
import PDFKit
import UniformTypeIdentifiers


struct AuxiliaryGuideView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var store: AuxiliaryGuideStore
    @StateObject private var reader = AuxiliaryGuideReader()
    @State private var query = ""
    @State private var matches: [AuxiliaryGuideSearchHit] = []
    @State private var searching = false
    @State private var sidebar = true
    @State private var importing = false
    @State private var exporting = false
    @State private var exportFile = AuxiliaryGuidePDF(data: Data())
    @State private var pageNumber = "1"
    @State private var bookmarkTitle = ""
    @State private var bookmarkPage = 0
    @State private var bookmarkDigest: String?
    @State private var addingBookmark = false
    @State private var removingCopy = false
    private var currentBookmark: AuxiliaryGuideBookmark? { store.reading.bookmarks.first { $0.page == reader.page } }
    private var searchKey: String { "\(store.copy?.digest ?? "")|\(query)" }

    init(store: AuxiliaryGuideStore, query: String = "") {
        self.store = store
        _query = State(initialValue: query)
    }

    var body: some View {
        VStack(spacing: 0) {
            header.studioToolPanel(studio, padding: 0)
                .padding(studio ? 10 : 0)
            if !studio { Divider() }
            if store.busy {
                HStack {
                    ProgressView(value: store.progress).frame(maxWidth: 260)
                    Text("Downloading…").font(.caption)
                    Button("Cancel") { store.cancelDownload() }
                    Spacer()
                }.padding(10)
                Divider()
            }
            if let document = store.document {
                HSplitView {
                    if sidebar { navigation.frame(minWidth: 220, idealWidth: 280, maxWidth: 370) }
                    VStack(spacing: 0) {
                        pageControls.studioToolPanel(studio, padding: 0)
                        Divider()
                        AuxiliaryGuideCanvas(reader: reader, document: document, initialPage: store.reading.page, pageChanged: readingCallback(for: store.copy?.digest))
                            .studioToolPanel(studio, padding: 1)
                    }.frame(minWidth: 390)
                }
            } else {
                ContentUnavailableView {
                    Label("AUXFOG Offline Reference", systemImage: "book.closed")
                } description: {
                    Text("Download CISA’s Auxiliary Communications Field Operations Guide, or import a PDF you already have. The saved copy opens here without internet.")
                } actions: {
                    Button("Download Official PDF") { store.download() }.buttonStyle(.borderedProminent).disabled(store.busy)
                    Button("Import PDF…") { importing = true }.disabled(store.busy)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 680, minHeight: 540)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf]) { result in
            do { store.importPDF(try result.get()) } catch { store.message = "Import cancelled or unavailable: \(error.localizedDescription)" }
        }
        .fileExporter(isPresented: $exporting, document: exportFile, contentType: .pdf, defaultFilename: "AUXFOG.pdf") { result in
            if case .failure(let error) = result { store.message = "Export failed: \(error.localizedDescription)" }
        }
        .alert("Bookmark This Page", isPresented: $addingBookmark) {
            TextField("Bookmark name", text: $bookmarkTitle)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                do {
                    guard store.copy?.digest == bookmarkDigest else { throw AuxiliaryGuideStore.error("The PDF changed. Open the desired page and bookmark it again.") }
                    try store.bookmark(page: bookmarkPage, title: bookmarkTitle)
                } catch { store.message = error.localizedDescription }
            }
        } message: { Text("PDF page \(bookmarkPage + 1). Bookmarks are saved separately; the official PDF stays intact.") }
        .alert("Remove Offline PDF?", isPresented: $removingCopy) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                reader.flush()
                do { try store.removeOfflineCopy() } catch { store.message = error.localizedDescription }
            }
        } message: { Text("You’ll need to download or import the guide again to read it offline. Its bookmarks and reading position will be retained.") }
        .task(id: searchKey) { await search() }
        .onChange(of: reader.page) { _, page in pageNumber = String(page + 1) }
        .onDisappear { reader.flush() }
        .studioToolWindow()
    }
    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    if studio {
                        StudioToolHeading(title: "AUXFOG Field Guide", symbol: "book.closed",
                                          subtitle: "Auxiliary Communications Field Operations Guide")
                    } else {
                        Text("Auxiliary Communications Field Operations Guide").font(.headline)
                    }
                    if let copy = store.copy {
                        Text("\(copy.edition) · \(copy.pages) PDF pages · \(ByteCountFormatter.string(fromByteCount: Int64(copy.bytes), countStyle: .file))")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("\(copy.origin == .cisa ? "Downloaded" : "Imported") \(copy.savedAt.formatted(date: .abbreviated, time: .shortened)) · Available offline")
                            .font(.caption).foregroundStyle(.secondary)
                    } else { Text("CISA / DHS · Official download: June 2016 edition").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if studio, store.copy != nil {
                    StudioMapMetric(title: store.reading.bookmarks.count == 1 ? "bookmark" : "bookmarks",
                                    value: store.reading.bookmarks.count, symbol: "bookmark")
                }
                Menu {
                    Button(store.copy == nil ? "Download Official PDF" : "Download Official Copy Again") { reader.flush(); store.download() }
                        .disabled(store.busy)
                    Button("Import PDF…") { reader.flush(); importing = true }.disabled(store.busy)
                    if let bytes = store.data {
                        Button("Export PDF…") { exportFile = .init(data: bytes); exporting = true }
                        if let url = store.fileURL { ShareLink("Share PDF", item: url) }
                    }
                    Divider()
                    Link("Source PDF", destination: AuxiliaryGuideStore.sourceURL)
                    Link("CISA Guide and App Information", destination: AuxiliaryGuideStore.informationURL)
                    if store.copy != nil {
                        Divider()
                        Button("Remove Offline Copy…", role: .destructive) { removingCopy = true }.disabled(store.busy)
                    }
                } label: { Label("Guide", systemImage: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize()
            }
            Text(store.message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            Text("This is a dated reference guide. Check current CISA guidance and your agency’s communications plan before relying on frequencies or procedures. Newer eFOG updates are distributed through CISA’s Public Safety Library.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(studio ? 10 : 14)
    }
    private var pageControls: some View {
        HStack(spacing: 10) {
            Button { sidebar.toggle() } label: { Image(systemName: "sidebar.left") }.help("Show contents, search and bookmarks")
            Button { reader.go(to: reader.page - 1) } label: { Image(systemName: "chevron.left") }.disabled(reader.page == 0).help("Previous PDF page")
            Text("PDF page").font(.caption)
            TextField("Page", text: $pageNumber).frame(width: 45).onSubmit { goToPage() }
                .accessibilityLabel("PDF page number")
            Text("of \(store.copy?.pages ?? 0)").font(.caption)
                .foregroundStyle(studio ? StudioDeskColors.highlight : Color.secondary)
            Button { reader.go(to: reader.page + 1) } label: { Image(systemName: "chevron.right") }
                .disabled(reader.page + 1 >= (store.copy?.pages ?? 0)).help("Next PDF page")
            Spacer(minLength: 5)
            Button {
                if let currentBookmark { store.removeBookmark(currentBookmark.id) }
                else {
                    bookmarkPage = reader.page; bookmarkDigest = store.copy?.digest
                    bookmarkTitle = "PDF page \(reader.page + 1)"; addingBookmark = true
                }
            } label: { Image(systemName: currentBookmark == nil ? "bookmark" : "bookmark.fill") }
                .help(currentBookmark == nil ? "Bookmark this page" : "Remove this page’s bookmark")
            Button { reader.view.zoomOut(nil) } label: { Image(systemName: "minus.magnifyingglass") }.help("Zoom out")
            Button("Fit") { reader.view.autoScales = true }.help("Fit the page to the reader")
            Button { reader.view.zoomIn(nil) } label: { Image(systemName: "plus.magnifyingglass") }.help("Zoom in")
        }.buttonStyle(.borderless).padding(10)
    }
    private var navigation: some View {
        VStack(spacing: 0) {
            TextField("Find text in PDF", text: Binding(get: { query }, set: { query = String($0.prefix(120)) })).textFieldStyle(.roundedBorder).padding(10)
            List {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 {
                    Section("Search Results") {
                        if searching { ProgressView("Searching pages…") }
                        ForEach(matches) { hit in
                            Button { reader.go(to: hit.page, query: query) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("PDF page \(hit.page + 1)").font(.headline)
                                        .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                                    Text(hit.snippet).font(.caption).lineLimit(4).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.plain)
                        }
                        if !searching && matches.isEmpty { Text("No text matches. Scanned pages may not contain searchable text.").font(.caption).foregroundStyle(.secondary) }
                        if matches.count == 200 { Text("Showing the first 200 matching pages.").font(.caption) }
                    }
                } else {
                    Section("Bookmarks") {
                        ForEach(store.reading.bookmarks.sorted { $0.page < $1.page }) { bookmark in
                            Button { reader.go(to: bookmark.page) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(bookmark.title)
                                    Text("PDF page \(bookmark.page + 1)").font(.caption)
                                        .foregroundStyle(studio ? StudioDeskColors.highlight : Color.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.plain)
                                .contextMenu { Button("Remove Bookmark", role: .destructive) { store.removeBookmark(bookmark.id) } }
                        }
                        if store.reading.bookmarks.isEmpty { Text("Bookmark useful pages with the ribbon button.").font(.caption).foregroundStyle(.secondary) }
                    }
                    Section("Contents") {
                        ForEach(reader.contents) { entry in
                            Button { reader.go(to: entry.page) } label: {
                                HStack(alignment: .top) {
                                    Text(entry.title).lineLimit(3)
                                    Spacer()
                                    Text("\(entry.page + 1)").font(.caption)
                                        .foregroundStyle(studio ? StudioDeskColors.highlight : Color.secondary)
                                }.padding(.leading, CGFloat(min(entry.depth, 4)) * 10)
                            }.buttonStyle(.plain)
                        }
                        if reader.contents.isEmpty { Text("This PDF has no embedded contents. Search by text or enter a PDF page number.").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }.listStyle(.sidebar).studioDetailList(studio)
        }
        .studioToolPanel(studio, padding: 0)
    }
    private func readingCallback(for digest: String?) -> (Int) -> Void {
        let store = store
        return { page in if store.copy?.digest == digest { store.setPage(page) } }
    }
    private func goToPage() {
        guard let number = Int(pageNumber), let copy = store.copy, (1...copy.pages).contains(number) else {
            pageNumber = String(reader.page + 1); store.message = "Enter a PDF page between 1 and \(store.copy?.pages ?? 0)."; return
        }
        reader.go(to: number - 1)
    }
    private func search() async {
        matches = []; searching = false
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2, let data = store.data else { return }
        searching = true
        do {
            try await Task.sleep(for: .milliseconds(300))
            let worker = Task.detached(priority: .userInitiated) { try AuxiliaryGuideSearch.pages(data: data, query: query) }
            let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            matches = result; searching = false
        } catch { if !Task.isCancelled { searching = false; store.message = "PDF search failed: \(error.localizedDescription)" } }
    }
}

private struct AuxiliaryGuideCanvas: NSViewRepresentable {
    @ObservedObject var reader: AuxiliaryGuideReader
    let document: PDFDocument
    let initialPage: Int
    let pageChanged: (Int) -> Void
    func makeNSView(context: Context) -> PDFView {
        reader.configure(document: document, start: initialPage, pageChanged: pageChanged)
        return reader.view
    }
    func updateNSView(_ view: PDFView, context: Context) { reader.configure(document: document, start: initialPage, pageChanged: pageChanged) }
}

struct AuxiliaryGuidePDF: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
