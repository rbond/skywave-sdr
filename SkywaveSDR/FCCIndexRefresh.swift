import Combine
import Darwin
import Foundation

enum FCCIndexRefresh {
    static let source = URL(string: "https://data.fcc.gov/download/pub/uls/complete/l_LMpriv.zip")!
    private static let maximumDownload: Int64 = 1_073_741_824

    enum Outcome: Sendable {
        case unchanged(FCCIndexInfo)
        case updated(FCCIndexInfo)
    }

    struct Progress: Sendable {
        let text: String
        let fraction: Double?
    }

    static func run(destination: URL = NearbyDatabase.downloadedURL,
                    source: URL = FCCIndexRefresh.source,
                    progress: @escaping @Sendable (Progress) -> Void) async throws -> Outcome {
        let directory = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lockFile = directory.appendingPathComponent(".refresh-lock")
        let lock = open(lockFile.path, O_CREAT | O_WRONLY | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw RadioError.message("Could not open the FCC refresh lock.") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            throw RadioError.message("Another Skywave window or instance is refreshing the FCC index.")
        }
        // The exclusive lock also lets a retry clear a staged file left by an interrupted app.
        let staging = directory.appendingPathComponent(".FCCNearby.staging.sqlite")
        let file = directory.appendingPathComponent(".FCCDownload.staging.zip")
        for temporary in [staging, file] where FileManager.default.fileExists(atPath: temporary.path) {
            try FileManager.default.removeItem(at: temporary)
        }
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: staging)
        }
        let current = NearbyDatabase.info(at: destination)
        var request = URLRequest(url: source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        if let etag = current?.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let modified = current?.lastModified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
        progress(Progress(text: "Connecting to the FCC…", fraction: nil))
        let download = ArchiveDownload(destination: file, progress: progress)
        let http = try await download.run(request)
        try Task.checkCancellation()
        if http.statusCode == 304, let current { return .unchanged(current) }
        guard http.statusCode == 200 else {
            SkywaveLog.event(.database, "FCC server returned HTTP \(http.statusCode).", level: .warning)
            throw RadioError.message("The FCC download failed (HTTP \(http.statusCode)).")
        }
        let fileSize = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard fileSize > 0, fileSize <= maximumDownload else {
            throw RadioError.message("The FCC archive was empty or exceeded the supported download size.")
        }
        let archive = try FCCArchive(url: file)
        let publication = try archive.publication()
        if let current, current.publication.date >= publication.date { return .unchanged(current) }

        // Write alongside the destination so replacement is one atomic rename.
        var validators: [String: String] = [:]
        validators["etag"] = http.value(forHTTPHeaderField: "ETag")
        validators["last_modified"] = http.value(forHTTPHeaderField: "Last-Modified")
        let count = try FCCIndexBuilder.build(archive: archive, publication: publication, destination: staging,
                                              asOf: .now, validators: validators) { stage, fraction in
            progress(Progress(text: stage, fraction: 0.50 + 0.49 * fraction))
        }
        guard let verified = NearbyDatabase.info(at: staging), verified.count == count else {
            throw RadioError.message("The refreshed FCC database could not be verified.")
        }
        let disk = try FileHandle(forWritingTo: staging)
        defer { try? disk.close() }
        try disk.synchronize()
        try Task.checkCancellation()
        guard rename(staging.path, destination.path) == 0 else {
            let message = String(cString: strerror(errno))
            throw RadioError.message("Could not replace the FCC database. \(message)")
        }
        return .updated(FCCIndexInfo(url: destination, publication: publication, count: count,
                                     etag: validators["etag"], lastModified: validators["last_modified"]))
    }

    private final class ArchiveDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let destination: URL
        private let progress: @Sendable (Progress) -> Void
        private let lock = NSLock()
        private var continuation: CheckedContinuation<HTTPURLResponse, Error>?
        private var task: URLSessionDownloadTask?
        private var canceled = false
        // URLSession calls these delegates on its serial delegate queue.
        private var reportedBytes: Int64 = 0
        private var fileError: Error?

        init(destination: URL, progress: @escaping @Sendable (Progress) -> Void) {
            self.destination = destination
            self.progress = progress
        }

        func run(_ request: URLRequest) async throws -> HTTPURLResponse {
            let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    lock.withLock {
                        if canceled {
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                        let task = session.downloadTask(with: request)
                        self.continuation = continuation
                        self.task = task
                        task.resume()
                    }
                }
            } onCancel: {
                let task = self.lock.withLock {
                    self.canceled = true
                    return self.task
                }
                task?.cancel()
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { return }
            do { try FileManager.default.moveItem(at: location, to: destination) }
            catch { fileError = error }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let continuation = lock.withLock {
                let value = self.continuation
                self.continuation = nil
                self.task = nil
                return value
            }
            let response = task.response as? HTTPURLResponse
            if let fileError { continuation?.resume(throwing: fileError) }
            else if let error, response?.statusCode != 304 { continuation?.resume(throwing: error) }
            else if let response { continuation?.resume(returning: response) }
            else { continuation?.resume(throwing: RadioError.message("The FCC server returned an unexpected response.")) }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if totalBytesWritten > maximumDownload {
                fileError = RadioError.message("The FCC archive exceeded the supported download size.")
                downloadTask.cancel()
                return
            }
            guard totalBytesWritten - reportedBytes >= 2_097_152 ||
                  totalBytesWritten == totalBytesExpectedToWrite else { return }
            reportedBytes = totalBytesWritten
            let megabytes = totalBytesWritten / 1_048_576
            let expected = totalBytesExpectedToWrite
            let fraction = expected > 0 ? 0.50 * min(1, Double(totalBytesWritten) / Double(expected)) : nil
            let size = expected > 0 ? "\(megabytes) of \(expected / 1_048_576) MiB" : "\(megabytes) MiB"
            progress(Progress(text: "Downloading FCC data · \(size)", fraction: fraction))
        }
    }
}

@MainActor
final class FCCIndexRefreshController: ObservableObject {
    @Published private(set) var info: FCCIndexInfo?

    init(info: FCCIndexInfo? = NearbyDatabase.info(at: NearbyDatabase.downloadedURL)) {
        self.info = info
    }

    @Published private(set) var status = ""
    @Published private(set) var progress: FCCIndexRefresh.Progress?
    @Published private(set) var failed = false
    @Published private(set) var revision = UUID()

    private var task: Task<FCCIndexRefresh.Outcome, Error>?
    private var runID: UUID?
    private var stopping = false

    func start() {
        guard task == nil else { return }
        SkywaveLog.event(.database, "FCC database refresh started.")
        let id = UUID()
        runID = id
        stopping = false
        failed = false
        status = ""
        let firstDownload = info == nil
        progress = FCCIndexRefresh.Progress(text: firstDownload ? "Preparing FCC download…" : "Preparing FCC refresh…", fraction: nil)
        let report: @Sendable (FCCIndexRefresh.Progress) -> Void = { [weak self] update in
            Task { @MainActor in
                guard let self, self.runID == id, !self.stopping else { return }
                // Download callbacks can reach the main actor after indexing begins.
                if self.progress?.fraction ?? 0 > 0.5, update.fraction ?? 0 <= 0.5 { return }
                self.progress = update
            }
        }
        let work = Task.detached(priority: .utility) { try await FCCIndexRefresh.run(progress: report) }
        task = work
        Task {
            defer {
                progress = nil
                task = nil
                runID = nil
                stopping = false
            }
            do {
                switch try await work.value {
                case .unchanged(let current):
                    SkywaveLog.event(.database, "FCC database is already current.")
                    info = current
                    status = "The latest FCC snapshot is already in use."
                    if firstDownload { revision = UUID() }
                case .updated(let current):
                    SkywaveLog.event(.database, "FCC database updated (\(current.count) candidates).")
                    info = current
                    let action = firstDownload ? "installed" : "updated"
                    status = "FCC database \(action) · \(current.count.formatted()) licensed candidates."
                    revision = UUID()
                }
            } catch {
                if stopping || error is CancellationError {
                    SkywaveLog.event(.database, "FCC database refresh canceled.")
                    status = firstDownload ? "FCC download canceled." : "FCC refresh canceled."
                } else {
                    SkywaveLog.failure(.database, "FCC database refresh failed.", error)
                    failed = true
                    status = error.localizedDescription + (info == nil ? "" : " The previous database is still available.")
                }
            }
        }
    }

    func cancel() {
        guard let task else { return }
        stopping = true
        progress = FCCIndexRefresh.Progress(text: info == nil ? "Canceling FCC download…" : "Canceling FCC refresh…", fraction: nil)
        task.cancel()
    }
}
