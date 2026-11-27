import Foundation
import Combine

/// Temporary performance cache, separate from pass archives and Mac downloads.
/// Expired Apple data is never displayed and is pruned on load/refresh.
@MainActor final class PlanningWeatherStore: ObservableObject {
    static let shared = PlanningWeatherStore()
    @Published private(set) var revision = 0
    @Published private(set) var loading: Set<String> = []
    @Published private(set) var problems: [String: String] = [:]
    private var forecasts: [String: PlanningWeatherForecast] = [:]
    private var inFlight: [String: Task<PlanningWeatherForecast, Error>] = [:]
    private let client: any PlanningWeatherClient
    private let file: URL
    private let now: () -> Date
    init(client: any PlanningWeatherClient = ApplePlanningWeatherClient(), directory: URL? = nil, now: @escaping () -> Date = Date.init) {
        self.client = client; self.now = now
        file = (directory ?? URL.cachesDirectory.appendingPathComponent("Skywave SDR/Planning Weather")).appendingPathComponent("temporary-v1.json")
        if let data = try? Data(contentsOf: file), data.count <= 2_000_000,
           let values = try? JSONDecoder().decode([PlanningWeatherForecast].self, from: data), values.count <= 8 {
            for value in values where value.valid && value.isFresh(at: now()) {
                forecasts[PlanningWeatherForecast.key(latitude: value.latitude, longitude: value.longitude)] = value
            }
        }
        persist()
    }
    func value(latitude: Double, longitude: Double) -> PlanningWeatherForecast? {
        let value = forecasts[PlanningWeatherForecast.key(latitude: latitude, longitude: longitude)]
        return value?.isFresh(at: now()) == true ? value : nil
    }
    func refresh(latitude: Double, longitude: Double, force: Bool = false) async {
        guard latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude), (-180...180).contains(longitude) else { return }
        let key = PlanningWeatherForecast.key(latitude: latitude, longitude: longitude)
        if !force, value(latitude: latitude, longitude: longitude) != nil { return }
        if let existing = inFlight[key] { _ = try? await existing.value; return }
        let client = client, date = now()
        let worker = Task { try await client.forecast(latitude: latitude, longitude: longitude, now: date) }
        inFlight[key] = worker; loading.insert(key); problems[key] = nil
        do {
            let result = try await worker.value
            guard result.valid, result.isFresh(at: now()),
                  PlanningWeatherForecast.key(latitude: result.latitude, longitude: result.longitude) == key else { throw PlanningWeatherFailure.invalid }
            forecasts[key] = result
        } catch { problems[key] = "Forecast unavailable. Check internet access and WeatherKit availability, then refresh. \(error.localizedDescription)" }
        inFlight[key] = nil; loading.remove(key)
        forecasts = forecasts.filter { $0.value.isFresh(at: now()) }
        if forecasts.count > 8 {
            for old in forecasts.values.sorted(by: { $0.fetchedAt > $1.fetchedAt }).dropFirst(8) {
                forecasts[PlanningWeatherForecast.key(latitude: old.latitude, longitude: old.longitude)] = nil
            }
        }
        persist(); revision += 1
    }
    private func persist() {
        let values = forecasts.values.filter { $0.valid && $0.isFresh(at: now()) }
        if let data = try? JSONEncoder().encode(Array(values)), data.count <= 2_000_000 {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }
}
