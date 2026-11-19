import Foundation
import Network

/// Serves only this run's finished HLS files, on a loopback-only ephemeral port.
/// AVFoundation needs HTTP for HLS; no LAN listener or external server is used.
final class BroadcastTVStreamServer: @unchecked Sendable {
    private let folder: URL
    private let token = UUID().uuidString
    private let queue = DispatchQueue(label: "com.skywave.tv.playback")
    private let queueKey = DispatchSpecificKey<Bool>()
    private var listener: NWListener?
    private var connections: [UUID: NWConnection] = [:]
    private var pending: CheckedContinuation<URL, Error>?
    private var stopped = false

    init(folder: URL) {
        self.folder = folder.resolvingSymlinksInPath().standardizedFileURL
        queue.setSpecific(key: queueKey, value: true)
    }

    deinit { listener?.stateUpdateHandler = nil; listener?.newConnectionHandler = nil; listener?.cancel(); connections.values.forEach { $0.cancel() } }

    func start() async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    guard !stopped, listener == nil else {
                        continuation.resume(throwing: CancellationError()); return
                    }
                    pending = continuation
                    do {
                        let parameters = NWParameters.tcp
                        parameters.requiredInterfaceType = .loopback
                        parameters.acceptLocalOnly = true
                        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
                        let listener = try NWListener(using: parameters)
                        self.listener = listener
                        listener.stateUpdateHandler = { [weak self] state in
                            guard let self else { return }
                            switch state {
                            case .ready:
                                guard let port = listener.port else { self.shutdown(); return }
                                self.pending?.resume(returning: URL(string: "http://127.0.0.1:\(port.rawValue)/\(self.token)/\(BroadcastTVLiveStream.playlistName)")!)
                                self.pending = nil
                            case .failed(let error):
                                self.pending?.resume(throwing: error); self.pending = nil; self.shutdown()
                            default: break
                            }
                        }
                        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
                        listener.start(queue: queue)
                        queue.asyncAfter(deadline: .now() + 5) { [weak self] in
                            if self?.pending != nil { self?.shutdown() }
                        }
                    } catch {
                        pending?.resume(throwing: error); pending = nil; shutdown()
                    }
                }
            }
        } onCancel: { self.stop() }
    }

    func stop() {
        if DispatchQueue.getSpecific(key: queueKey) == true { shutdown() }
        else { queue.sync { shutdown() } }
    }

    private func shutdown() {
        stopped = true
        pending?.resume(throwing: CancellationError()); pending = nil
        listener?.stateUpdateHandler = nil; listener?.newConnectionHandler = nil
        listener?.cancel(); listener = nil
        let active = connections.values; connections.removeAll()
        active.forEach { $0.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        guard !stopped, connections.count < 12 else { connection.cancel(); return }
        let id = UUID(); connections[id] = connection
        connection.start(queue: queue)
        receive(connection, id: id, header: Data())
        queue.asyncAfter(deadline: .now() + 10) { [weak self, weak connection] in
            guard let self, let connection, self.connections[id] != nil else { return }
            self.close(connection, id: id)
        }
    }

    private func close(_ connection: NWConnection, id: UUID) {
        connections.removeValue(forKey: id); connection.cancel()
    }

    private func receive(_ connection: NWConnection, id: UUID, header: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { [weak self] data, _, complete, error in
            guard let self, self.connections[id] != nil else { return }
            var header = header; if let data { header.append(data) }
            guard header.count <= 8_192 else { self.reply(connection, id: id, status: "431 Request Header Fields Too Large"); return }
            if let end = header.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(connection, id: id, header: header[..<end.lowerBound])
            } else if complete || error != nil { self.close(connection, id: id) }
            else { self.receive(connection, id: id, header: header) }
        }
    }

    private func respond(_ connection: NWConnection, id: UUID, header: Data) {
        guard let text = String(data: header, encoding: .utf8), let first = text.components(separatedBy: "\r\n").first else {
            reply(connection, id: id, status: "400 Bad Request"); return
        }
        let fields = first.split(separator: " ")
        guard fields.count == 3, fields[2] == "HTTP/1.1" || fields[2] == "HTTP/1.0" else {
            reply(connection, id: id, status: "400 Bad Request"); return
        }
        let method = fields[0]
        guard method == "GET" || method == "HEAD" else {
            reply(connection, id: id, status: "405 Method Not Allowed", headers: ["Allow": "GET, HEAD"]); return
        }
        let path = String(fields[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        let prefix = "/\(token)/"
        guard path.hasPrefix(prefix) else { reply(connection, id: id, status: "404 Not Found"); return }
        let name = String(path.dropFirst(prefix.count))
        guard name == BroadcastTVLiveStream.playlistName || BroadcastTVLiveStream.isSegment(name) else {
            reply(connection, id: id, status: "404 Not Found"); return
        }
        let file = folder.appendingPathComponent(name).resolvingSymlinksInPath().standardizedFileURL
        guard file.deletingLastPathComponent().path == folder.path,
              let size = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), size.isRegularFile == true,
              let count = size.fileSize, count > 0, count <= 32 * 1_024 * 1_024,
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            reply(connection, id: id, status: "404 Not Found"); return
        }
        var headers = ["Content-Type": name.hasSuffix(".m3u8") ? "application/vnd.apple.mpegurl" : "video/mp2t",
                       "Accept-Ranges": "bytes"]
        let rangeLine = text.components(separatedBy: "\r\n").dropFirst().first { $0.lowercased().hasPrefix("range:") }
        var range = 0..<data.count
        if let rangeLine {
            let value = rangeLine.dropFirst("range:".count).trimmingCharacters(in: .whitespaces)
            guard let parsed = Self.byteRange(value, count: data.count) else {
                reply(connection, id: id, status: "416 Range Not Satisfiable", headers: ["Content-Range": "bytes */\(data.count)"]); return
            }
            range = parsed
            headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(data.count)"
        }
        headers["Content-Length"] = String(range.count)
        reply(connection, id: id, status: rangeLine == nil ? "200 OK" : "206 Partial Content", headers: headers,
              body: method == "HEAD" ? Data() : data.subdata(in: range))
    }

    static func byteRange(_ value: String, count: Int) -> Range<Int>? {
        guard value.hasPrefix("bytes="), !value.contains(","), count > 0 else { return nil }
        let parts = value.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        if parts[0].isEmpty {
            guard let suffix = Int(parts[1]), suffix > 0 else { return nil }
            return max(0, count - suffix)..<count
        }
        guard let start = Int(parts[0]), start >= 0, start < count else { return nil }
        if parts[1].isEmpty { return start..<count }
        guard let last = Int(parts[1]), last >= start else { return nil }
        return start..<(min(last, count - 1) + 1)
    }

    private func reply(_ connection: NWConnection, id: UUID, status: String,
                       headers: [String: String] = [:], body: Data = Data()) {
        var headers = headers
        if headers["Content-Length"] == nil { headers["Content-Length"] = String(body.count) }
        headers["Cache-Control"] = "no-store"
        headers["Connection"] = "close"
        var data = Data(("HTTP/1.1 \(status)\r\n" + headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)\r\n" }.joined() + "\r\n").utf8)
        data.append(body)
        connection.send(content: data, completion: .contentProcessed { [weak self] _ in self?.close(connection, id: id) })
    }
}
