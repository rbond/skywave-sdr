import Foundation
import AVFoundation
import ImageIO

struct SignalMediaInventory: Sendable {
    var files: [String: URL] = [:]
    var bytes: Int64 = 0
    var catalogBytes: Int64 = 0
    var availableBytes: Int64?
}

struct SignalOfflinePlan: Sendable {
    struct File: Sendable {
        let name: String
        let url: URL
        let bytes: Int64
        let modified: Date?
    }
    var files: [File] = []
    var unavailable: [String] = []
    var current = 0
    var updates = 0
    var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
}

struct SignalTransfer: Sendable {
    var processed = 0
    var bytes: Int64 = 0
    var failed: [String] = []
}

extension SignalLibrary {
    private static let maximumFileBytes = 64_000_000
    func inventory(_ names: Set<String>) -> SignalMediaInventory {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
        let local = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        var result = SignalMediaInventory()
        var indexed = Set<String>()
        for file in local {
            guard let info = try? file.resourceValues(forKeys: keys), info.isRegularFile == true,
                  let size = info.fileSize, size > 0 else { continue }
            if file.lastPathComponent == "catalog.json" {
                result.catalogBytes = Int64(size)
            } else {
                indexed.insert(file.lastPathComponent)
                result.bytes += Int64(size)
            }
        }
        for name in names {
            if let path = try? fileURL(name), indexed.contains(path.lastPathComponent) { result.files[name] = path }
        }
        result.availableBytes = freeSpace()
        return result
    }

    private func freeSpace() -> Int64? {
        let volume = FileManager.default.fileExists(atPath: folder.path) ? folder : folder.deletingLastPathComponent()
        if let bytes = try? volume.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, bytes > 0 { return bytes }
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: volume.path)
        return (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
    }

    // Request file metadata in small batches. MediaWiki may normalize spaces,
    // capitalization, and redirected titles before returning the file pages.
    private func lookup(_ names: [String]) async throws -> [String: SignalOfflinePlan.File] {
        func title(_ name: String) -> String { name.hasPrefix("File:") ? name : "File:" + name }
        let titles = names.map(title).joined(separator: "|")
        let data = try await api([.init(name: "action", value: "query"), .init(name: "titles", value: titles),
            .init(name: "prop", value: "imageinfo"), .init(name: "iiprop", value: "url|size|timestamp"),
            .init(name: "redirects", value: "1")])
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = root["query"] as? [String: Any],
              let pages = query["pages"] as? [String: [String: Any]], !pages.isEmpty else {
            throw SignalLibraryError.metadata
        }
        var aliases: [String: String] = [:]
        var info: [String: [String: Any]] = [:]
        for field in ["normalized", "redirects"] {
            for row in query[field] as? [[String: Any]] ?? [] {
                if let from = row["from"] as? String, let to = row["to"] as? String { aliases[from] = to }
            }
        }
        for page in pages.values {
            if let key = page["title"] as? String, let files = page["imageinfo"] as? [[String: Any]] {
                info[key] = files.first
            }
        }
        let parser = ISO8601DateFormatter()
        var result: [String: SignalOfflinePlan.File] = [:]
        for name in names {
            var key = title(name)
            for _ in 0..<6 {
                guard let to = aliases[key] else { break }
                key = to
            }
            guard let file = info[key] ?? info[key.replacingOccurrences(of: "_", with: " ")],
                  let size = file["size"] as? Int, size > 0, size <= Self.maximumFileBytes,
                  let link = file["url"] as? String, let url = URL(string: link), Self.valid(url),
                  (try? fileURL(name)) != nil else { continue }
            let modified = (file["timestamp"] as? String).flatMap { parser.date(from: $0) }
            result[name] = .init(name: name, url: url, bytes: Int64(size), modified: modified)
        }
        return result
    }

    func plan(_ names: Set<String>, progress: @Sendable (Int) async -> Void) async throws -> SignalOfflinePlan {
        let ordered = names.sorted()
        let local = inventory(names)
        var plan = SignalOfflinePlan()
        if Date().timeIntervalSince(checkStarted) > 1800 {
            checkedMedia.removeAll()
            checkStarted = Date()
        }
        var requested = false
        for start in stride(from: 0, to: ordered.count, by: 35) {
            try Task.checkCancellation()
            let batch = Array(ordered[start..<min(start + 35, ordered.count)])
            let pending = batch.filter { checkedMedia[$0] == nil }
            if !pending.isEmpty {
                if requested { try await Task.sleep(for: .seconds(1)) }
                let files = try await lookup(pending)
                checkedMedia.merge(files) { _, new in new }
                requested = true
            }
            for name in batch {
                if let cached = local.files[name] {
                    let date = try? cached.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    if let modified = checkedMedia[name]?.modified, let date, modified.timeIntervalSince(date) > 1 {
                        plan.updates += 1
                    } else {
                        plan.current += 1
                        continue
                    }
                }
                if let file = checkedMedia[name] { plan.files.append(file) }
                else { plan.unavailable.append(name) }
            }
            await progress(start + batch.count)
        }
        checkedMedia.removeAll()
        checkStarted = .distantPast
        return plan
    }

    /// Existing files survive a cancelled transfer or failed replacement. File modification
    /// dates let a subsequent check distinguish a new wiki revision from a cached one.
    func transfer(_ files: [SignalOfflinePlan.File], progress: @Sendable (SignalTransfer) async -> Void) async throws {
        var status = SignalTransfer()
        for file in files {
            try Task.checkCancellation()
            if let free = freeSpace(), free < file.bytes + 50_000_000 { throw SignalLibraryError.space }
            do {
                let stored = try await store(file)
                status.bytes += stored.bytes
            } catch SignalLibraryError.media {
                status.failed.append(file.name)
            }
            status.processed += 1
            await progress(status)
            if status.processed < files.count { try await Task.sleep(for: .milliseconds(500)) }
        }
    }

    func media(_ name: String) async throws -> URL {
        let destination = try fileURL(name)
        if let size = try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 { return destination }
        guard let file = try await lookup([name])[name] else { throw SignalLibraryError.media }
        return try await store(file).url
    }

    private func store(_ file: SignalOfflinePlan.File) async throws -> (url: URL, bytes: Int64) {
        let destination = try fileURL(file.name)
        let ext = destination.pathExtension
        try Task.checkCancellation()
        // An individual preview might have been opened while the estimate was being prepared.
        if let attributes = try? destination.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
           let size = attributes.fileSize, size > 0, let date = attributes.contentModificationDate,
           file.modified.map({ $0.timeIntervalSince(date) <= 1 }) ?? true {
            return (destination, 0)
        }
        let data = try await fetch(file.url, Self.maximumFileBytes)
        try Task.checkCancellation()
        // A recompressed picture can legitimately differ from the advertised size.
        if ["jpg","jpeg","png","gif","webp","bmp"].contains(ext) {
            guard let image = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetStatus(image) == .statusComplete,
                  CGImageSourceGetCount(image) > 0 else { throw SignalLibraryError.media }
        } else if ext == "ogg" {
            guard data.starts(with: Data("OggS".utf8)), data.count == file.bytes else { throw SignalLibraryError.media }
        } else {
            guard (try? AVAudioPlayer(data: data).duration) ?? 0 > 0 else { throw SignalLibraryError.media }
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: destination, options: .atomic)
        if let date = file.modified {
            try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: destination.path)
        }
        return (destination, Int64(data.count))
    }
}
