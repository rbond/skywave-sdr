import Foundation
import Combine
import CryptoKit
import PDFKit

struct AuxiliaryGuideBookmark: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var page: Int
    var title: String
}

struct AuxiliaryGuideReadingState: Codable, Sendable {
    var page = 0
    var bookmarks: [AuxiliaryGuideBookmark] = []
}

struct AuxiliaryGuideCopy: Codable, Sendable {
    enum Origin: String, Codable, Sendable { case cisa, imported }
    var digest: String
    var origin: Origin
    var savedAt: Date
    var pages: Int
    var bytes: Int
    var filename: String?
    var edition: String { origin == .cisa ? "Version 1.1 · June 2016 edition" : "Imported PDF · edition not verified" }
}

struct AuxiliaryGuideLibrary: Codable, Sendable {
    var version = 1
    var current: AuxiliaryGuideCopy?
    // Reading positions and bookmarks belong to the exact PDF, not page numbers
    // in a replacement edition. Reimporting a previous copy restores its notes.
    var reading: [String: AuxiliaryGuideReadingState] = [:]
}

@MainActor final class AuxiliaryGuideStore: ObservableObject {
    static let shared = AuxiliaryGuideStore()
    static let sourceURL = URL(string: "https://www.cisa.gov/sites/default/files/publications/AUXFOG%20June%202016%20-%20508%20Reviewed%20-%20Final%20%282-16-17%29_0.pdf")!
    static let informationURL = URL(string: "https://www.cisa.gov/safecom/eauxfog-mobile-app")!
    nonisolated static let maxBytes = 25_000_000
    nonisolated static let maxPages = 2_000
    let directory: URL
    @Published private(set) var library = AuxiliaryGuideLibrary()
    @Published private(set) var document: PDFDocument?
    private(set) var data: Data?
    @Published private(set) var busy = false
    @Published private(set) var progress = 0.0
    @Published var message = "Download the official AUXFOG PDF once to read it offline."
    private var downloadTask: Task<Void, Never>?
    var copy: AuxiliaryGuideCopy? { library.current }
    var reading: AuxiliaryGuideReadingState { copy.flatMap { library.reading[$0.digest] } ?? .init() }
    var fileURL: URL? { copy.map { directory.appendingPathComponent($0.digest + ".pdf") } }
    private var metadataURL: URL { directory.appendingPathComponent("library-v1.json") }

    init(directory: URL? = nil) {
        self.directory = directory ?? URL.applicationSupportDirectory.appendingPathComponent("Skywave SDR/Field Guides/AUXFOG", isDirectory: true)
        guard FileManager.default.fileExists(atPath: metadataURL.path) else { return }
        do {
            let metadata = try Self.readBounded(metadataURL, limit: 2_000_000)
            let library = try JSONDecoder().decode(AuxiliaryGuideLibrary.self, from: metadata)
            guard Self.valid(library) else { throw Self.error("Invalid saved guide metadata.") }
            self.library = library
            if let copy = library.current {
                let bytes = try Self.readBounded(self.directory.appendingPathComponent(copy.digest + ".pdf"), limit: Self.maxBytes)
                let document = try Self.validatePDF(bytes)
                guard Self.digest(bytes) == copy.digest, bytes.count == copy.bytes, document.pageCount == copy.pages else {
                    throw Self.error("The cached PDF does not match its saved record.")
                }
                self.document = document; data = bytes
                message = "Offline copy available."
            }
            self.library = library
        } catch { self.library.current = nil; message = "Could not open the saved guide: \(error.localizedDescription) Download or import a PDF to recover. Existing files have been retained." }
    }

    static func error(_ message: String) -> NSError { NSError(domain: "Skywave.AUXFOG", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func validDigest(_ value: String) -> Bool { value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }
    static func valid(_ library: AuxiliaryGuideLibrary) -> Bool {
        guard library.version == 1, library.reading.count <= 200 else { return false }
        if let copy = library.current {
            guard validDigest(copy.digest), (1...maxPages).contains(copy.pages), (1...maxBytes).contains(copy.bytes),
                  copy.savedAt.timeIntervalSince1970.isFinite, (copy.filename?.utf8.count ?? 0) <= 200 else { return false }
            if let state = library.reading[copy.digest], state.page >= copy.pages || state.bookmarks.contains(where: { $0.page >= copy.pages }) { return false }
        }
        return library.reading.allSatisfy { key, value in
            validDigest(key) && (0..<maxPages).contains(value.page) && value.bookmarks.count <= 500 &&
            Set(value.bookmarks.map(\.id)).count == value.bookmarks.count && Set(value.bookmarks.map(\.page)).count == value.bookmarks.count &&
            value.bookmarks.allSatisfy { (0..<maxPages).contains($0.page) && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.title.utf8.count <= 240 }
        }
    }
    static func readBounded(_ url: URL, limit: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var result = Data()
        while let chunk = try handle.read(upToCount: min(65_536, limit + 1 - result.count)), !chunk.isEmpty {
            result.append(chunk)
            guard result.count <= limit else { throw error("This file exceeds the \(limit / 1_000_000) MB limit.") }
        }
        return result
    }
    static func validatePDF(_ data: Data) throws -> PDFDocument {
        guard !data.isEmpty, data.count <= maxBytes, data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil,
              let document = PDFDocument(data: data), !document.isLocked, (1...maxPages).contains(document.pageCount) else {
            throw error("Choose an unlocked PDF with 1–\(maxPages) pages, no larger than 25 MB.")
        }
        return document
    }
    private func write(_ library: AuxiliaryGuideLibrary) throws {
        guard Self.valid(library) else { throw Self.error("Invalid guide reading state or bookmark limit reached.") }
        let bytes = try JSONEncoder().encode(library)
        guard bytes.count <= 2_000_000 else { throw Self.error("The guide bookmark library is full.") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try bytes.write(to: metadataURL, options: .atomic)
    }

    /// The immutable PDF is written before the metadata pointer. Failed downloads,
    /// validation or writes never replace the currently published offline copy.
    func install(_ bytes: Data, origin: AuxiliaryGuideCopy.Origin, filename: String? = nil) throws {
        let document = try Self.validatePDF(bytes), digest = Self.digest(bytes)
        var next = library
        next.current = .init(digest: digest, origin: origin, savedAt: Date(), pages: document.pageCount, bytes: bytes.count,
                             filename: filename.map { String($0.prefix(50)) })
        if next.reading[digest] == nil { next.reading[digest] = .init() }
        guard Self.valid(next) else { throw Self.error("The saved guide history is full or invalid.") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(digest + ".pdf")
        try bytes.write(to: destination, options: .atomic)
        try write(next)
        let previous = fileURL
        library = next; self.document = document; data = bytes
        if let previous, previous != destination { try? FileManager.default.removeItem(at: previous) }
        message = "Saved \(document.pageCount) pages for offline use."
    }
    func importPDF(_ url: URL) {
        guard !busy else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do { try install(Self.readBounded(url, limit: Self.maxBytes), origin: .imported, filename: url.lastPathComponent) }
        catch { message = "Import failed: \(error.localizedDescription)" }
    }
    func setPage(_ page: Int) {
        guard let copy, (0..<copy.pages).contains(page), reading.page != page else { return }
        var next = library; var state = reading; state.page = page; next.reading[copy.digest] = state
        do { try write(next); library = next } catch { message = "Reading position could not be saved: \(error.localizedDescription)" }
    }
    func bookmark(page: Int, title: String) throws {
        guard let copy, (0..<copy.pages).contains(page) else { throw Self.error("Open a guide page first.") }
        var next = library; var state = reading
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = state.bookmarks.firstIndex(where: { $0.page == page }) { state.bookmarks[index].title = title }
        else { state.bookmarks.append(.init(page: page, title: title)) }
        next.reading[copy.digest] = state; try write(next); library = next
    }
    func removeBookmark(_ id: UUID) {
        guard let copy else { return }
        var next = library; var state = reading; state.bookmarks.removeAll { $0.id == id }; next.reading[copy.digest] = state
        do { try write(next); library = next } catch { message = error.localizedDescription }
    }
    func removeOfflineCopy() throws {
        guard !busy else { return }
        let previous = fileURL
        var next = library; next.current = nil
        try write(next); library = next; data = nil; document = nil
        if let previous { try? FileManager.default.removeItem(at: previous) }
        message = "Offline PDF removed. Reading positions and bookmarks will return if you download or import the same PDF again."
    }
    func cancelDownload() { downloadTask?.cancel() }
    func download() {
        guard !busy else { return }
        busy = true; progress = 0; message = "Downloading the official CISA AUXFOG PDF…"
        downloadTask = Task {
            defer { busy = false; downloadTask = nil }
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            do {
                var request = URLRequest(url: Self.sourceURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
                request.setValue("SkywaveSDR/0.6 AUXFOG offline reference", forHTTPHeaderField: "User-Agent")
                let (stream, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    throw Self.error("CISA returned HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0). Use Source PDF in your browser and Import PDF if necessary.")
                }
                guard response.expectedContentLength <= Self.maxBytes else { throw Self.error("The download exceeds 25 MB.") }
                var bytes = Data()
                for try await byte in stream {
                    try Task.checkCancellation()
                    guard bytes.count < Self.maxBytes else { throw Self.error("The download exceeds 25 MB.") }
                    bytes.append(byte)
                    if bytes.count % 65_536 == 0, response.expectedContentLength > 0 { progress = min(1, Double(bytes.count) / Double(response.expectedContentLength)) }
                }
                try Task.checkCancellation()
                try install(bytes, origin: .cisa)
                progress = 1
            } catch {
                message = Task.isCancelled ? "Download cancelled. \(copy == nil ? "You can try again when ready." : "Your offline copy is unchanged.")" :
                    "Download failed: \(error.localizedDescription)\(copy == nil ? "" : " Your offline copy is unchanged.")"
            }
        }
    }
}

struct AuxiliaryGuideSearchHit: Identifiable, Sendable {
    var page: Int
    var snippet: String
    var id: Int { page }
}

enum AuxiliaryGuideSearch {
    static func pages(data: Data, query: String) throws -> [AuxiliaryGuideSearchHit] {
        let query = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        guard query.count >= 2, let document = PDFDocument(data: data) else { return [] }
        var results: [AuxiliaryGuideSearchHit] = []
        for index in 0..<min(document.pageCount, AuxiliaryGuideStore.maxPages) {
            try Task.checkCancellation()
            guard let text = document.page(at: index)?.string,
                  let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
            let start = text.index(range.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
            let end = text.index(range.upperBound, offsetBy: 100, limitedBy: text.endIndex) ?? text.endIndex
            results.append(.init(page: index, snippet: text[start..<end].components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")))
            if results.count == 200 { break }
        }
        return results
    }
}
