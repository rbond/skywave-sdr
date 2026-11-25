import Foundation
import PDFKit
import CoreText
import Darwin

@main struct AuxiliaryGuideCheck {
    static func require(_ value: Bool, _ message: String) {
        if !value { FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8)); Darwin.exit(1) }
    }
    static func rejects(_ message: String, _ action: () throws -> Void) {
        do { try action(); require(false, "Expected rejection: \(message)") } catch {}
    }
    static func fixture(_ text: [String]) -> Data {
        let bytes = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 400, height: 500)
        let consumer = CGDataConsumer(data: bytes)!
        let context = CGContext(consumer: consumer, mediaBox: &bounds, nil)!
        for line in text {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 25, y: 450)
            let attributes = [kCTFontAttributeName: CTFontCreateWithName("Helvetica" as CFString, 16, nil)]
            let string = NSAttributedString(string: line, attributes: attributes as [NSAttributedString.Key: Any])
            CTLineDraw(CTLineCreateWithAttributedString(string), context)
            context.endPDFPage()
        }
        context.closePDF()
        return bytes as Data
    }
    @MainActor static func main() async {
        do { try await run() }
        catch { FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8)); Darwin.exit(1) }
    }
    @MainActor static func run() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let folder = URL.temporaryDirectory.appendingPathComponent("skywave-auxfog-check-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AuxiliaryGuideStore(directory: folder)
        let original = fixture(["Emergency communications", "Mutual aid channels", "Field antennas"])
        let replacement = fixture(["Another edition", "Updated antenna reference"])
        try store.install(original, origin: .cisa)
        require(store.document?.pageCount == 3 && store.data == original && store.fileURL != nil, "Validated PDF is cached with matching metadata")
        store.setPage(2)
        try store.bookmark(page: 1, title: "Mutual aid")
        let bookmarkID = store.reading.bookmarks[0].id
        try store.bookmark(page: 1, title: "Channel list")
        require(store.reading.bookmarks.count == 1 && store.reading.bookmarks[0].id == bookmarkID, "Rename preserves one bookmark per page")
        let cold = AuxiliaryGuideStore(directory: folder)
        require(cold.data == original && cold.reading.page == 2 && cold.reading.bookmarks[0].title == "Channel list", "Offline cold launch restores PDF, reading position and bookmarks")
        let url = store.fileURL!, metadata = folder.appendingPathComponent("library-v1.json")
        let metadataBefore = try Data(contentsOf: metadata)
        rejects("HTML instead of PDF") { try store.install(Data("<html>Not a PDF</html>".utf8), origin: .cisa) }
        rejects("truncated PDF") { try store.install(Data("%PDF-1.4 broken".utf8), origin: .cisa) }
        rejects("oversized PDF") { try store.install(Data(repeating: 0, count: AuxiliaryGuideStore.maxBytes + 1), origin: .imported) }
        rejects("out-of-range bookmark") { try store.bookmark(page: 3, title: "Invalid") }
        rejects("blank bookmark") { try store.bookmark(page: 0, title: " ") }
        require(try store.data == original && Data(contentsOf: metadata) == metadataBefore && Data(contentsOf: url) == original, "Failed validation leaves offline PDF and metadata intact")
        let locked = PDFDocument(data: original)!
        let encrypted = locked.dataRepresentation(options: [PDFDocumentWriteOption.userPasswordOption: "test-password", PDFDocumentWriteOption.ownerPasswordOption: "owner-password"])!
        rejects("locked PDF") { try store.install(encrypted, origin: .imported) }
        let hits = try AuxiliaryGuideSearch.pages(data: original, query: "MUTUAL AID")
        require(hits.count == 1 && hits[0].page == 1 && hits[0].snippet.lowercased().contains("mutual aid"), "Text search is case-insensitive and identifies the physical PDF page")
        require(try AuxiliaryGuideSearch.pages(data: original, query: "z").isEmpty, "Short searches are ignored")
        let task = Task.detached {
            try? await Task.sleep(for: .milliseconds(100))
            return try AuxiliaryGuideSearch.pages(data: original, query: "channels")
        }
        task.cancel()
        switch await task.result { case .failure(let error): require(error is CancellationError, "Search cancellation propagates"); case .success: require(false, "Cancelled search should stop") }
        try store.install(replacement, origin: .imported, filename: "Updated guide.pdf")
        require(store.reading.page == 0 && store.reading.bookmarks.isEmpty && store.copy?.origin == .imported, "Replacement PDF has independent reading state and clear provenance")
        try store.install(original, origin: .imported)
        require(store.reading.page == 2 && store.reading.bookmarks[0].id == bookmarkID, "Reimporting exact PDF restores its own saved state")
        try store.removeOfflineCopy()
        require(store.copy == nil && store.document == nil && !FileManager.default.fileExists(atPath: url.path), "Removing the PDF releases its offline cache")
        try store.install(original, origin: .cisa)
        require(store.reading.bookmarks[0].id == bookmarkID && store.reading.page == 2, "Removing and redownloading preserves bookmarks")
        let bytesBefore = try Data(contentsOf: metadata)
        let backup = folder.appendingPathExtension("backup")
        try FileManager.default.moveItem(at: folder, to: backup)
        try Data("Block directory creation".utf8).write(to: folder)
        rejects("storage failure") { try store.install(replacement, origin: .cisa) }
        require(store.data == original && store.copy?.digest == AuxiliaryGuideStore.digest(original), "Failed disk write does not publish a replacement")
        require(try Data(contentsOf: backup.appendingPathComponent("library-v1.json")) == bytesBefore, "Failed disk write preserves previous durable metadata")
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.moveItem(at: backup, to: folder)
        try Data("tampered".utf8).write(to: url)
        let damaged = AuxiliaryGuideStore(directory: folder)
        require(damaged.document == nil && damaged.copy == nil && damaged.message.contains("retained"), "Tampered cache is not displayed or overwritten")
        require(try Data(contentsOf: metadata) == bytesBefore, "Recovery leaves damaged library metadata untouched")
        try damaged.install(original, origin: .cisa)
        require(damaged.reading.bookmarks[0].id == bookmarkID, "Repairing the exact PDF retains prior bookmarks")
        var invalid = damaged.library; invalid.current?.digest = "../outside"
        require(!AuxiliaryGuideStore.valid(invalid), "Metadata digest cannot escape cache directory")
        damaged.removeBookmark(bookmarkID)
        require(damaged.reading.bookmarks.isEmpty, "Bookmark removal persists")
        print("PASS: bounded PDF validation, atomic offline storage, bookmark/page persistence, edition replacement, search/cancellation and corruption recovery")
        let reader = AuxiliaryGuideReader()
        reader.view.frame = CGRect(x: 0, y: 0, width: 650, height: 720)
        let readerPDF = PDFDocument(data: original)!
        let outline = PDFOutline(), section = PDFOutline()
        section.label = "Mutual aid"
        section.destination = PDFDestination(page: readerPDF.page(at: 1)!, at: CGPoint(x: 0, y: 480))
        outline.insertChild(section, at: 0); readerPDF.outlineRoot = outline
        var pageEvents: [Int] = []
        reader.configure(document: readerPDF, start: 2) { pageEvents.append($0) }
        reader.view.layoutDocumentView()
        try await Task.sleep(for: .milliseconds(50))
        require(reader.page == 2 && reader.view.currentPage === readerPDF.page(at: 2), "Reader restores physical PDF page without a window")
        require(reader.contents.count == 1 && reader.contents[0].page == 1, "Embedded contents resolves to the correct PDF page")
        reader.go(to: 1, query: "mutual aid")
        require(reader.view.currentSelection?.string?.lowercased() == "mutual aid", "Selecting a search result highlights the actual PDF text")
        reader.flush()
        require(pageEvents.last == 1, "Reader reports reading position for persistence")
        let newer = PDFDocument(data: replacement)!
        reader.go(to: 2)
        var newEvents: [Int] = []
        reader.configure(document: newer, start: 0) { newEvents.append($0) }
        try await Task.sleep(for: .milliseconds(450))
        require(reader.page == 0 && reader.contents.isEmpty && newEvents.allSatisfy { $0 == 0 }, "Replacing the reader cancels delayed page saves from the previous PDF")
        reader.flush()
        print("PASS: native PDF reader page restore, contents, text highlighting and replacement callbacks without opening a window")

        let realURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".build/auxfog-check/AUXFOG-official.pdf")
        if FileManager.default.fileExists(atPath: realURL.path) {
            let real = try AuxiliaryGuideStore.readBounded(realURL, limit: AuxiliaryGuideStore.maxBytes)
            let pdf = try AuxiliaryGuideStore.validatePDF(real)
            require(pdf.pageCount > 50, "Official guide has expected substantial content")
            require(try !AuxiliaryGuideSearch.pages(data: real, query: "antenna").isEmpty, "Official guide text is searchable")
            let image = pdf.page(at: 0)!.thumbnail(of: NSSize(width: 480, height: 720), for: .mediaBox)
            let png = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
            try png.write(to: realURL.deletingLastPathComponent().appendingPathComponent("official-cover.png"))
            print("PASS: official CISA PDF: \(pdf.pageCount) pages; cover rendered without opening a window")
        }
        if CommandLine.arguments.contains("--live-download") {
            let live = AuxiliaryGuideStore(directory: folder.appendingPathComponent("live"))
            live.download()
            let deadline = Date().addingTimeInterval(90)
            while live.busy && Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
            live.cancelDownload()
            require(live.document != nil && live.copy?.origin == .cisa, "Live production URLSession download: \(live.message)")
            print("PASS: production CISA download validated and saved offline")
        }
    }
}
