import Foundation
@testable import SkywaveSDR

// Exercise the production Mac download controls with two shared images and one missing file.
private actor CatalogServer {
    var requests = [String]()
    private let image = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=")!
    func data(_ url: URL) throws -> Data {
        if url.path != "/api.php" {
            requests.append(url.lastPathComponent)
            return image
        }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let query = items.first(where: { $0.name == "query" })?.value {
            let unknown = query.contains("Category:UNID")
            var results: [String: Any] = [:]
            for i in (unknown ? 550...950 : 1...550) {
                let name = "Test \(i)"
                let fields: [String: Any] = ["Frequencies": [14074000], "Mode": ["USB"],
                    "Picture": [i == 710 ? "Missing.png" : (unknown ? "B.png" : "A.png")]]
                results[name] = ["fulltext": name, "fullurl": "https://www.sigidwiki.com/wiki/Test_\(i)", "printouts": fields]
            }
            return try JSONSerialization.data(withJSONObject: ["query": ["results": results]])
        }
        let pages: [String: Any] = [
            "1": ["title": "File:A.png", "imageinfo": [["url": "https://www.sigidwiki.com/images/A.png", "size": image.count]]],
            "2": ["title": "File:B.png", "imageinfo": [["url": "https://www.sigidwiki.com/images/B.png", "size": image.count]]],
            "-1": ["title": "File:Missing.png", "missing": ""]
        ]
        return try JSONSerialization.data(withJSONObject: ["query": ["pages": pages]])
    }
}

@MainActor private func verify() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try checkSkywaveHelp(folder)
    try DecodedWaterfallChecks.run()
    try await checkDecoderTraining(folder)
    try await checkDiscoveries(folder)
    let server = CatalogServer()
    let library = SignalLibrary(folder: folder, fetch: { url, _ in try await server.data(url) })
    let browser = SignalIDBrowser(storage: library)
    let manager = SignalOfflineManager()
    func wait(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(12)
        while !condition() {
            if Date() > deadline { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    await browser.refresh(initial: true)
    precondition(browser.signals.count == 950 && browser.catalog?.unknownCount == 401)
    manager.check(browser)
    try await wait { !manager.busy }
    precondition(manager.phase == .ready && manager.changes == 0 && manager.plan.files.count == 2)
    let initial = await server.requests
    precondition(initial.isEmpty)
    manager.start(browser)
    try await wait { manager.status.processed == 1 }
    manager.cancel()
    try await wait { !manager.busy }
    precondition(manager.phase == .paused && browser.images.count == 1 && !browser.updatingOffline)
    manager.start(browser)
    try await wait { !manager.busy }
    precondition(manager.phase == .done && manager.complete == 2 && manager.total == 3)
    precondition(manager.missing == ["Missing.png"] && browser.images.count == 2)
    let transfers = await server.requests
    precondition(transfers == ["A.png", "B.png"])
    let disconnected = SignalIDBrowser(storage: SignalLibrary(folder: folder, fetch: { _, _ in throw URLError(.notConnectedToInternet) }))
    await disconnected.refresh(initial: true)
    precondition(disconnected.signals.count == 950 && disconnected.error.isEmpty && disconnected.images.count == 2)
    print("Mac library controls passed • overlapping categories, estimate only, pause, resume, partial availability and offline reopening")
}

@_cdecl("signal_browser_check") func mainCheck() -> Int32 {
    MainActor.assumeIsolated {
        var result: Int32?
        Task { @MainActor in
            do { try await verify(); result = 0 }
            catch { print(error); result = 1 }
        }
        while result == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return result!
    }
}
