import Foundation

private actor FakeWiki {
    let image = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=")!
    private(set) var downloads = [String]()
    private(set) var last = SignalTransfer()
    var broken = false
    func damage() { broken = true }
    func record(_ value: SignalTransfer) { last = value }

    func fetch(_ url: URL) throws -> Data {
        if url.path != "/api.php" {
            downloads.append(url.lastPathComponent)
            if broken { return Data("Error".utf8) }
            return image
        }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        guard let titles = items?.first(where: { $0.name == "titles" })?.value else { throw URLError(.badURL) }
        // Simulate MediaWiki returning normalized and redirected titles in arbitrary order.
        let query: [String: Any] = [
            "normalized": [["from": "File:A_one.png", "to": "File:A one.png"]],
            "redirects": [["from": "File:B.png", "to": "File:Other.png"]],
            "pages": [
                "-1": ["title": "File:Missing.png", "missing": ""],
                "88": ["title": "File:Other.png", "imageinfo": [["size": image.count, "timestamp": "2025-01-01T00:00:00Z",
                    "url": "https://www.sigidwiki.com/images/b.png"]]],
                "10": ["title": "File:A one.png", "imageinfo": [["size": image.count, "timestamp": "2025-01-01T00:00:00Z",
                    "url": "https://www.sigidwiki.com/images/a.png"]]],
                "17": ["title": "File:Outside.png", "imageinfo": [["size": image.count,
                    "url": "https://example.org/not-a-wiki-file.png"]]]
            ]
        ]
        precondition(titles.contains("File:"))
        return try JSONSerialization.data(withJSONObject: ["query": query])
    }
}

func checkOfflineLibrary(at folder: URL) async throws {
    let fixture = Data(#"""
    {"query":{"results":{"test":{"fulltext":"Report","fullurl":"https://www.sigidwiki.com/wiki/Report",
    "printouts":{"Frequencies":[14074000],"Picture":["[[File:A_one.png|400px]]"],"Signal file":["N/A"]}}}}}
    """#.utf8)
    let (reports, _) = try SignalCatalog.parse(fixture, unidentified: true)
    let report = reports[0]
    precondition(report.unidentified && report.picture == "A_one.png" && report.audio == nil)
    precondition(report.rank(at: 14074000, mode: "USB", width: nil, period: nil, spacing: nil).0 == 0)
    let wiki = FakeWiki()
    let library = SignalLibrary(folder: folder, fetch: { url, _ in try await wiki.fetch(url) })
    let names = Set(["A_one.png", "B.png", "Missing.png", "Outside.png", "A_one.png"])
    let first = try await library.plan(names) { _ in }
    precondition(first.files.count == 2 && first.unavailable.count == 2)
    precondition(first.bytes == Int64(2 * wiki.image.count))

    let task = Task {
        try await library.transfer(first.files) { _ in
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    do {
        try await task.value
        fatalError("Cancellation did not stop the second download")
    } catch is CancellationError {}
    let reopened = SignalLibrary(folder: folder, fetch: { url, _ in try await wiki.fetch(url) })
    let resume = try await reopened.plan(names) { _ in }
    precondition(resume.current == 1 && resume.files.map(\.name) == ["B.png"])
    try await reopened.transfer(resume.files) { value in await wiki.record(value) }
    let downloads = await wiki.downloads
    precondition(downloads == ["a.png", "b.png"])
    let inventory = await reopened.inventory(names)
    precondition(inventory.bytes == first.bytes && inventory.files.count == 2)

    // A later revision must be offered again. A malformed replacement must leave
    // the last valid offline copy readable.
    let previous = inventory.files["B.png"]!
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: previous.path)
    let revision = try await reopened.plan(names) { _ in }
    precondition(revision.updates == 1 && revision.current == 1)
    await wiki.damage()
    try await reopened.transfer(revision.files) { value in await wiki.record(value) }
    let status = await wiki.last
    let bytes = try Data(contentsOf: previous)
    precondition(status.failed == ["B.png"] && bytes == wiki.image)
    print("Unidentified reports, metadata normalization, missing files, pause, resume and atomic replacement passed")
}
