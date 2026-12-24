import Foundation

/// This is a one-way projection. No Remote control messages, station settings,
/// raw radio packets, private notes, or paths are encoded by these types.
enum LiveModule: String, CaseIterable, Sendable {
    case aircraft, aprs, digital, calendar, discoveries

    var title: String {
        switch self {
        case .aircraft: "Aircraft"
        case .aprs: "Local APRS"
        case .digital: "Digital Modes"
        case .calendar: "Activity Calendar"
        case .discoveries: "Signal Discovery"
        }
    }

    var refreshSeconds: Int {
        switch self {
        case .calendar, .discoveries: 30
        default: 3
        }
    }
}

struct LiveModuleKey: Hashable, Sendable {
    let slot: LiveSlot
    let module: LiveModule
}

struct LiveStationItem: Encodable, Sendable {
    var timestampMs: Int64
    var id: String?
    var callsign: String?
    var lat, lon: Double?
    var altitudeFt, verticalFpm: Int?
    var speedKt, trackDeg: Double?
    var symbol, weather, telemetry: String?
    var frequency: UInt32?
    var mode, text: String?
    var snr: Int?
    var grid, label, unit: String?
    var checks, active: Int?
    var classification: String?
    var calendarHz: UInt32?
    var lowerHz, upperHz: Double?
    var rows: [Data]?
    var rowMs: Int?
    var clipId, iqId: String?

    static func time(_ date: Date) -> Int64 {
        let ms = date.timeIntervalSince1970 * 1000
        return ms.isFinite && ms > 0 && ms < Double(Int64.max) ? Int64(ms) : 0
    }

    static func locator(_ raw: String?) -> String? {
        guard let grid = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              grid.wholeMatch(of: #/[A-R]{2}[0-9]{2}(?:[A-X]{2}(?:[0-9]{2})?)?/#) != nil else { return nil }
        return grid
    }

    static func call(_ raw: String?) -> String? {
        guard let call = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              call.wholeMatch(of: #/[A-Z0-9+\/-]{1,24}/#) != nil else { return nil }
        return call
    }
}

struct LiveStationSnapshot: Encodable, Sendable {
    let v = 1
    let module: LiveModule.RawValue
    let receiver: LiveSlot.RawValue
    let timestampMs: Int64
    let items: [LiveStationItem]
    let homeGrid: String?

    init(_ key: LiveModuleKey, items: [LiveStationItem], homeGrid: String? = nil) {
        module = key.module.rawValue
        receiver = key.slot.rawValue
        timestampMs = LiveStationItem.time(.now)
        self.items = items
        self.homeGrid = key.module == .digital && !items.isEmpty ? LiveStationItem.locator(homeGrid) : nil
    }
}

struct LiveRecordingMetadata: Encodable, Sendable {
    let v = 1
    let kind, receiver, title: String
    let timestampMs: Int64
    let frequency, sampleRate: UInt32
    let durationMs: Int
    let format: String
    let ttlSeconds: Int
}

enum LiveContributionError: LocalizedError {
    case invalid(String), rejected, unsupported, full, connection

    var errorDescription: String? {
        switch self {
        case .invalid(let reason): reason
        case .rejected: "Publisher token rejected. Stop sharing and check the token."
        case .unsupported: "Use a Skywave Live relay with accounts and station modules enabled."
        case .full: "Recording storage is full or the upload exceeds the relay limit."
        case .connection: "Couldn’t reach the selected relay."
        }
    }
}

/// Dedicated low-priority HTTP session. A slow upload cannot hold the live
/// spectrum socket, its audio queue, or the Mac radio's main-actor loop.
final class LiveStationTransport: Sendable {
    private let root: URL
    private let token: String
    private let session: URLSession

    init(destination: LiveDestination, token: String, loopbackPort: UInt16? = nil) throws {
        var base = destination.dashboard.deletingLastPathComponent()
        if destination == .local, let port = loopbackPort {
            base = URL(string: "http://127.0.0.1:\(port)/")!
        }
        root = base.appending(path: "publish")
        self.token = try LivePublisherCredential.validate(token)
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource = 180
        config.networkServiceType = .background
        session = URLSession(configuration: config, delegate: LiveSessionDelegate(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    private func request(_ url: URL, type: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        return request
    }

    func send(_ snapshot: LiveStationSnapshot) async throws {
        var request = request(root.appending(path: "modules").appending(path: snapshot.module), type: "application/json")
        request.timeoutInterval = 8
        let body = try JSONEncoder().encode(snapshot)
        guard body.count <= 2 * 1024 * 1024 else { throw LiveContributionError.invalid("Share fewer waterfalls.") }
        _ = try await upload(request, body: body, expecting: 204)
    }

    func share(_ data: Data, metadata: LiveRecordingMetadata) async throws -> String {
        var request = request(root.appending(path: "recordings"), type: "application/octet-stream")
        request.setValue(try JSONEncoder().encode(metadata).base64EncodedString(), forHTTPHeaderField: "X-Skywave-Metadata")
        let reply = try await upload(request, body: data, expecting: 201)
        struct Receipt: Decodable { let id: String }
        guard let id = try? JSONDecoder().decode(Receipt.self, from: reply).id,
              id.wholeMatch(of: #/[A-Z2-7]{26}/#) != nil else { throw LiveContributionError.connection }
        return id
    }

    private func upload(_ request: URLRequest, body: Data, expecting: Int) async throws -> Data {
        try Task.checkCancellation()
        let (data, response) = try await session.upload(for: request, from: body)
        try Task.checkCancellation()
        switch (response as? HTTPURLResponse)?.statusCode {
        case expecting: return data
        case 401, 403: throw LiveContributionError.rejected
        case 404, 405: throw LiveContributionError.unsupported
        case 413, 507: throw LiveContributionError.full
        case 400, 422: throw LiveContributionError.invalid("The relay declined the selected data. Review its format and fields.")
        default: throw LiveContributionError.connection
        }
    }
}
