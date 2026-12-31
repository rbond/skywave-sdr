import Combine
import Foundation

enum PhoneWeatherFeed: Hashable, Codable, Sendable, CaseIterable {
    case data(NOAASpaceWeather.Feed)
    case index(NOAASpaceWeather.Index)
    case bulletins

    static let allCases = NOAASpaceWeather.Feed.allCases.map(Self.data)
        + NOAASpaceWeather.Index.allCases.map(Self.index) + [.bulletins]

    var url: URL {
        switch self {
        case .data(let feed): feed.url
        case .index(let index): index.url
        case .bulletins: NOAASpaceWeather.bulletinURL
        }
    }

    var name: String {
        switch self {
        case .data(let feed): feed.rawValue
        case .index(let index): index.name
        case .bulletins: "NOAA bulletins"
        }
    }
}

/// Store just the dashboard values. An unsuccessful feed keeps its own previous
/// observation and fetch time, even across launches and partial refreshes.
struct PhoneSpaceWeatherSnapshot: Codable, Sendable {
    private(set) var weather = NOAASpaceWeather()
    private(set) var ap: NOAASpaceWeather.Reading?
    private(set) var kp: NOAASpaceWeather.Reading?
    private(set) var bulletins: [NOAASpaceWeather.Bulletin] = []
    private(set) var lastSuccess: [PhoneWeatherFeed: Date] = [:]

    var lastUpdated: Date? { lastSuccess.values.max() }

    mutating func update(_ feed: PhoneWeatherFeed, data: Data, now: Date) throws {
        switch feed {
        case .data(let source):
            try weather.update(source, with: data)
        case .index(let index):
            let reading = try NOAASpaceWeather.decodeIndex(index, data: data, now: now).last
            if index == .ap { ap = reading } else { kp = reading }
        case .bulletins:
            bulletins = Array(try NOAASpaceWeather.decodeBulletins(data).prefix(8))
        }
        lastSuccess[feed] = now
    }
}

@MainActor
final class PhoneSpaceWeatherStore: ObservableObject {
    typealias Fetch = @Sendable (URL) async throws -> Data
    static let interval = 300

    @Published private(set) var snapshot = PhoneSpaceWeatherSnapshot()
    @Published private(set) var failed: Set<PhoneWeatherFeed> = []
    @Published private(set) var refreshing = false
    @Published private(set) var lastChecked: Date?
    private let cacheURL: URL
    private let fetch: Fetch
    private var loaded = false

    init(cacheURL: URL = URL.cachesDirectory.appending(path: "space-weather-v1.json"),
         fetch: @escaping Fetch = { try await PhoneSpaceWeatherStore.download($0) }) {
        self.cacheURL = cacheURL
        self.fetch = fetch
    }

    // The sheet's cancellable task owns the whole loop, including its requests.
    func run() async {
        await loadCache()
        // A rapid foreground transition can restart the task before the old
        // URLSession requests have finished unwinding.
        if refreshing {
            for await busy in $refreshing.values where !busy { break }
        }
        while !Task.isCancelled {
            let next = ContinuousClock.now.advanced(by: .seconds(Self.interval))
            await refresh()
            do { try await Task.sleep(until: next, clock: .continuous) }
            catch { return }
        }
    }

    func loadCache() async {
        guard !loaded else { return }
        let value = await Self.readCache(cacheURL)
        guard !loaded, !Task.isCancelled else { return }
        loaded = true
        if let value {
            snapshot = value
            failed = Set(PhoneWeatherFeed.allCases.filter { value.lastSuccess[$0] != value.lastUpdated })
        }
    }

    func refresh() async {
        guard !refreshing, !Task.isCancelled else { return }
        refreshing = true
        defer { refreshing = false }
        let (updated, missing) = await Self.requestFeeds(snapshot, fetch: fetch)
        guard !Task.isCancelled else { return }
        failed = missing
        lastChecked = .now
        guard missing.count < PhoneWeatherFeed.allCases.count else { return }
        snapshot = updated
        await Self.saveCache(updated, to: cacheURL)
    }

    nonisolated private static func requestFeeds(_ previous: PhoneSpaceWeatherSnapshot, fetch: @escaping Fetch)
        async -> (PhoneSpaceWeatherSnapshot, Set<PhoneWeatherFeed>) {
        await withTaskGroup(of: (PhoneWeatherFeed, Data?).self) { group in
            for feed in PhoneWeatherFeed.allCases {
                group.addTask { (feed, try? await fetch(feed.url)) }
            }
            var updated = previous
            var missing = Set<PhoneWeatherFeed>()
            let now = Date()
            for await (feed, data) in group {
                guard !Task.isCancelled else { break }
                guard let data else { missing.insert(feed); continue }
                do { try updated.update(feed, data: data, now: now) }
                catch { missing.insert(feed) }
            }
            return (updated, missing)
        }
    }

    nonisolated private static func download(_ url: URL) async throws -> Data {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        defer { bytes.task.cancel() }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let limit = 1_048_576
        guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }

    nonisolated private static func readCache(_ url: URL) async -> PhoneSpaceWeatherSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PhoneSpaceWeatherSnapshot.self, from: data)
    }

    nonisolated private static func saveCache(_ value: PhoneSpaceWeatherSnapshot, to url: URL) async {
        // iOS may evict this file. A missing cache never prevents a fresh fetch.
        try? JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
