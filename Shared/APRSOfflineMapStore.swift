import Combine
import Foundation

protocol APRSOfflineHTTPTransport: Sendable {
    func data(from url: URL, maximumBytes: Int) async throws -> Data
}

/// One ephemeral session reuses connections across a download's tile requests.
/// Each task keeps its own response bound and redirect/cancellation policy.
/// Tile rendering never calls this transport.
final class APRSOfflineHTTPClient: APRSOfflineHTTPTransport {
    private let session: URLSession

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.urlCache = nil; configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = 3
        configuration.timeoutIntervalForRequest = 30; configuration.timeoutIntervalForResource = 60
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: nil, delegateQueue: queue)
    }
    deinit { session.invalidateAndCancel() }

    func data(from url: URL, maximumBytes: Int) async throws -> Data {
        try await Request(url: url, maximumBytes: maximumBytes, session: session).run()
    }

    private final class Request: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let url: URL
        let maximumBytes: Int
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Data, Error>?
        private let session: URLSession
        private var task: URLSessionDataTask?
        private var buffer = Data()
        private var cancelled = false
        private var finished = false
        init(url: URL, maximumBytes: Int, session: URLSession) {
            self.url = url; self.maximumBytes = maximumBytes; self.session = session
        }
        func run() async throws -> Data {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in begin(continuation) }
            } onCancel: { self.cancel() }
        }
        private func begin(_ value: CheckedContinuation<Data, Error>) {
            lock.lock()
            guard !cancelled, APRSOfflineProvider.validURL(url) else {
                lock.unlock(); value.resume(throwing: CancellationError()); return
            }
            continuation = value
            var request = URLRequest(url: url)
            request.setValue(APRSOfflineProvider.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            let task = session.dataTask(with: request); task.delegate = self; self.task = task
            lock.unlock(); task.resume()
        }
        private func cancel() {
            lock.lock(); cancelled = true; let task = task; lock.unlock()
            task?.cancel(); finish(.failure(CancellationError()))
        }
        private func finish(_ result: Result<Data, Error>) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true; let value = continuation; continuation = nil
            let task = task; self.task = nil; lock.unlock()
            value?.resume(with: result); task?.cancel()
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            guard request.url.map(APRSOfflineProvider.validURL) == true else {
                completionHandler(nil)
                finish(.failure(APRSOfflineMapError.invalid("The map service redirected outside the supported download source.")))
                return
            }
            completionHandler(request)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url.map(APRSOfflineProvider.validURL) == true,
                  !((http.mimeType ?? "").contains("html")),
                  response.expectedContentLength <= Int64(maximumBytes) else {
                completionHandler(.cancel)
                finish(.failure(APRSOfflineMapError.invalid("The map service could not provide this download. Try again later or choose a smaller area.")))
                return
            }
            completionHandler(.allow)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard buffer.count <= maximumBytes - data.count else {
                finish(.failure(APRSOfflineMapError.invalid("A map tile exceeded the download size limit."))); return
            }
            buffer.append(data)
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error { finish(.failure(error)) }
            else { finish(.success(buffer)) }
        }
    }
}

actor APRSOfflineMapDownloader {
    let root: URL
    let transport: any APRSOfflineHTTPTransport
    init(root: URL, transport: any APRSOfflineHTTPTransport) { self.root = root; self.transport = transport }

    func download(id: UUID, name: String, plan: APRSOfflineMapPlan, location: APRSOfflineMapLocation? = nil,
                  progress: @escaping @Sendable (APRSOfflineDownloadProgress) async -> Void) async throws -> APRSOfflineMapPackage {
        guard location?.valid ?? true else { throw APRSOfflineMapError.invalid("Choose a valid location for this map.") }
        struct Metadata: Decodable { let tiles: [String]; let minzoom: Int; let maxzoom: Int }
        let metadataData = try await transport.data(from: APRSOfflineProvider.metadataURL, maximumBytes: 131_072)
        let metadata = try JSONDecoder().decode(Metadata.self, from: metadataData)
        guard metadata.minzoom == 0, metadata.maxzoom >= plan.detail.maxZoom,
              let template = metadata.tiles.first, APRSOfflineProvider.validTemplate(template) else {
            throw APRSOfflineMapError.invalid("This map source does not support the selected offline detail.")
        }
        let partial = root.appendingPathComponent(".partial-" + id.uuidString, isDirectory: true)
        let destination = root.appendingPathComponent(id.uuidString, isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: partial, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: partial) }
        var count = 0, bytes: Int64 = 0, next = 0, reserved: Int64 = 0
        let transport = self.transport
        try await withThrowingTaskGroup(of: (APRSOfflineTile, Data, Int64).self) { group in
            func enqueue(_ tile: APRSOfflineTile) throws {
                let allowance = min(Int64(2_000_000), APRSOfflineMapPlan.maximumBytes - bytes - reserved)
                guard allowance > 0 else {
                    throw APRSOfflineMapError.invalid("This download reached 50 MB. Choose a smaller area or Overview detail.")
                }
                reserved += allowance
                group.addTask {
                    try Task.checkCancellation()
                    let url = try APRSOfflineProvider.tileURL(template: template, tile: tile)
                    let data = try await transport.data(from: url, maximumBytes: Int(allowance))
                    try Task.checkCancellation()
                    try APRSOfflineVectorTile.validate(data)
                    return (tile, data, allowance)
                }
            }
            while next < min(3, plan.tiles.count) { try enqueue(plan.tiles[next]); next += 1 }
            while let (tile, data, allowance) = try await group.next() {
                try Task.checkCancellation()
                reserved -= allowance
                guard bytes <= APRSOfflineMapPlan.maximumBytes - Int64(data.count) else {
                    throw APRSOfflineMapError.invalid("This download reached 50 MB. Choose a smaller area or Overview detail; the unfinished area was not saved.")
                }
                let url = partial.appendingPathComponent(tile.relativePath)
                try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                bytes += Int64(data.count); count += 1
                await progress(.init(name: name, completedTiles: count, totalTiles: plan.tiles.count, bytes: bytes))
                if next < plan.tiles.count { try enqueue(plan.tiles[next]); next += 1 }
            }
        }
        try Task.checkCancellation()
        let package = APRSOfflineMapPackage(id: id, name: name, bounds: plan.bounds, minZoom: 0,
            maxZoom: plan.detail.maxZoom, tileCount: count, byteCount: bytes, downloadedAt: .now, sourceTemplate: template,
            location: location)
        guard package.valid, count == plan.tiles.count else { throw APRSOfflineMapError.invalid("The map download did not complete.") }
        try JSONEncoder().encode(package).write(to: partial.appendingPathComponent("package.json"), options: .atomic)
        try manager.moveItem(at: partial, to: destination)
        return package
    }
}

@MainActor final class APRSOfflineMapStore: ObservableObject {
    static let shared = APRSOfflineMapStore()
    @Published private(set) var packages: [APRSOfflineMapPackage] = []
    @Published private(set) var unreadablePackageIDs: [UUID] = []
    @Published private(set) var downloadProgress: APRSOfflineDownloadProgress?
    @Published var error: String?
    @Published var useOfflineMaps: Bool {
        didSet { preferences.set(useOfflineMaps, forKey: "aprs.offlineMaps.useDownloaded") }
    }
    private let root: URL
    private let preferences: UserDefaults
    private let downloader: APRSOfflineMapDownloader
    private var task: Task<Void, Never>?
    private var generation: UUID?
    private var foreground = true

    init(directory: URL? = nil, preferences: UserDefaults = .standard,
         transport: any APRSOfflineHTTPTransport = APRSOfflineHTTPClient()) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Skywave/APRSOfflineMaps", isDirectory: true)
        self.root = base; self.preferences = preferences
        useOfflineMaps = preferences.bool(forKey: "aprs.offlineMaps.useDownloaded")
        downloader = APRSOfflineMapDownloader(root: base, transport: transport)
        do {
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            var excluded = base; var values = URLResourceValues(); values.isExcludedFromBackup = true
            try? excluded.setResourceValues(values)
            // Only unfinished directories with our strict UUID naming are temporary.
            for url in try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) {
                if url.lastPathComponent.hasPrefix(".partial-"), UUID(uuidString: String(url.lastPathComponent.dropFirst(9))) != nil {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            reload()
        } catch { self.error = "Downloaded maps could not be opened: \(error.localizedDescription)" }
    }
    var sources: [APRSOfflineTileSource] {
        packages.map { .init(package: $0, directory: root.appendingPathComponent($0.id.uuidString, isDirectory: true)) }
    }
    var totalBytes: Int64 { packages.reduce(0) { $0 + $1.byteCount } }

    func startDownload(name: String, bounds: APRSOfflineBounds, detail: APRSOfflineDetail,
                       location: APRSOfflineMapLocation? = nil) throws {
        guard foreground else { throw APRSOfflineMapError.invalid("Open Skywave in the foreground to download a map.") }
        guard task == nil else { throw APRSOfflineMapError.invalid("Finish or cancel the current map download first.") }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard APRSOfflineMapPackage.validName(trimmed) else { throw APRSOfflineMapError.invalid("Enter a short map name without line breaks.") }
        guard location?.valid ?? true else { throw APRSOfflineMapError.invalid("Choose a valid location for this map.") }
        guard packages.count + unreadablePackageIDs.count < APRSOfflineMapPlan.maximumPackages else {
            throw APRSOfflineMapError.invalid("Up to 10 downloaded areas are kept on this device. Remove an area before downloading another.")
        }
        let plan = try APRSOfflineMapPlan.make(bounds: bounds, detail: detail)
        error = nil
        let id = UUID(); generation = id
        downloadProgress = .init(name: trimmed, completedTiles: 0, totalTiles: plan.tiles.count, bytes: 0)
        task = Task { [weak self, downloader] in
            do {
                _ = try await downloader.download(id: id, name: trimmed, plan: plan, location: location) { [weak self] value in
                    await self?.updateProgress(value, id: id)
                }
                self?.finish(id: id, error: nil)
            } catch is CancellationError { self?.finish(id: id, error: nil) }
            catch { self?.finish(id: id, error: Task.isCancelled ? nil : error.localizedDescription) }
        }
    }
    func cancelDownload() { task?.cancel() }
    func setForeground(_ active: Bool) { foreground = active; if !active { cancelDownload() } }

    func rename(id: UUID, name: String) throws {
        guard var package = packages.first(where: { $0.id == id }) else { return }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard APRSOfflineMapPackage.validName(name) else { throw APRSOfflineMapError.invalid("Enter a short map name without line breaks.") }
        package.name = name
        try JSONEncoder().encode(package).write(to: root.appendingPathComponent(id.uuidString).appendingPathComponent("package.json"), options: .atomic)
        reload()
    }
    func setLocation(id: UUID, location: APRSOfflineMapLocation?) throws {
        guard var package = packages.first(where: { $0.id == id }) else { return }
        guard location?.valid ?? true else { throw APRSOfflineMapError.invalid("Choose a valid location for this map.") }
        package.location = location
        try JSONEncoder().encode(package).write(to: root.appendingPathComponent(id.uuidString).appendingPathComponent("package.json"), options: .atomic)
        reload()
    }
    func remove(id: UUID) throws {
        guard packages.contains(where: { $0.id == id }) || unreadablePackageIDs.contains(id) else { return }
        try FileManager.default.removeItem(at: root.appendingPathComponent(id.uuidString, isDirectory: true))
        reload()
    }
    private func updateProgress(_ value: APRSOfflineDownloadProgress, id: UUID) {
        if generation == id { downloadProgress = value }
    }
    private func finish(id: UUID, error: String?) {
        guard generation == id else { return }
        task = nil; generation = nil; downloadProgress = nil; self.error = error
        reload()
    }
    private func reload() {
        do {
            var valid: [APRSOfflineMapPackage] = [], unreadable: [UUID] = []
            for directory in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                guard let id = UUID(uuidString: directory.lastPathComponent) else { continue }
                let file = directory.appendingPathComponent("package.json")
                guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 16_384,
                      let data = try? Data(contentsOf: file), let value = try? JSONDecoder().decode(APRSOfflineMapPackage.self, from: data),
                      value.id == id, value.valid else { unreadable.append(id); continue }
                valid.append(value)
            }
            packages = valid.sorted { $0.downloadedAt > $1.downloadedAt }; unreadablePackageIDs = unreadable.sorted { $0.uuidString < $1.uuidString }
        } catch { self.error = "Downloaded maps could not be read. Existing files were kept. \(error.localizedDescription)" }
    }
}
