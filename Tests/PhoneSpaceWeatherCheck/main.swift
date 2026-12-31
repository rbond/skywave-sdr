import Foundation

@main
struct PhoneSpaceWeatherCheck {
    @MainActor static func main() async throws {
        typealias NOAA = NOAASpaceWeather
        let cache = URL(filePath: ".build/phone-space-weather/\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: cache) }
        let now = Date()
        let today = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 86_400) * 86_400)
        let yesterday = today.addingTimeInterval(-86_400)
        func day(_ date: Date) -> String {
            date.formatted(.iso8601.year().month().day()).replacingOccurrences(of: "-", with: " ")
        }
        let time = now.addingTimeInterval(-60).ISO8601Format()
        let future = now.addingTimeInterval(10_800).ISO8601Format()
        // The same product can be issued several times. Only its repeated issue is a duplicate.
        let alerts = (0...9).map { i in
            ["product_id": "K04W", "issue_datetime": now.addingTimeInterval(Double(i - 10) * 60).ISO8601Format(),
             "message": "ALERT: Test \(i)"]
        }
        let fixtures: [URL: Data] = [
            NOAA.Feed.solar.url: Data("\(day(today)) 150 71".utf8),
            NOAA.Feed.scales.url: Data("""
                {"0":{"DateStamp":"\(today.ISO8601Format().prefix(10))","TimeStamp":"00:00:00",
                      "R":{"Scale":"0"},"S":{"Scale":"2"},"G":{"Scale":"1"}}}
                """.utf8),
            NOAA.Index.ap.url: Data("""
                \(day(yesterday)) 1 2 3 4 17 1 2 3 3 3 2 1 1
                \(day(today)) 1 2 3 4 99 1 2 3 3 3 2 1 1
                """.utf8),
            NOAA.Index.kp.url: Data("""
                [{"time_tag":"\(future)","Kp":8},{"time_tag":"\(time)","Kp":3.33}]
                """.utf8),
            NOAA.Feed.forecast.url: Data("""
                [{"time_tag":"\(time)","kp":3.33,"observed":"observed"},
                 {"time_tag":"\(future)","kp":5,"observed":"predicted"}]
                """.utf8),
            NOAA.Feed.xrays.url: Data("""
                [{"time_tag":"\(time)","energy":"0.1-0.8nm","flux":2.5e-6},
                 {"time_tag":"\(time)","energy":"0.05-0.4nm","flux":1.4e-7}]
                """.utf8),
            NOAA.Feed.wind.url: Data(#"[{"time_tag":"\#(time)","proton_speed":411}]"#.utf8),
            NOAA.Feed.field.url: Data(#"[{"time_tag":"\#(time)","bz_gsm":-2.1}]"#.utf8),
            NOAA.bulletinURL: try JSONSerialization.data(withJSONObject: alerts + [alerts[9]])
        ]
        precondition(PhoneSpaceWeatherStore.interval == 300)
        let store = PhoneSpaceWeatherStore(cacheURL: cache) { url in
            guard let data = fixtures[url] else { fatalError("Unexpected feed \(url)") }
            return data
        }
        await store.loadCache()
        precondition(store.snapshot.lastSuccess.isEmpty)
        await store.refresh()
        let first = store.snapshot
        precondition(store.failed.isEmpty && first.lastSuccess.count == 9)
        precondition(first.weather.solar?.flux == 150 && first.weather.solar?.sunspots == 71)
        let scales = first.weather.scales
        precondition(scales?.R.number == 0 && scales?.S.number == 2 && scales?.G.number == 1)
        precondition(first.ap?.time == yesterday && first.ap?.value == 17)
        precondition(first.kp?.value == 3.33 && first.weather.forecast.map(\.value) == [5])
        precondition(first.weather.xrays.map(\.value) == [2.5e-6])
        precondition(first.weather.wind?.value == 411 && first.weather.field?.value == -2.1)
        precondition(first.bulletins.map(\.title) == (2...9).reversed().map { "ALERT: Test \($0)" })

        let partial = PhoneSpaceWeatherStore(cacheURL: cache) { url in
            if url == NOAA.Feed.field.url { throw URLError(.timedOut) }
            if url == NOAA.Index.kp.url { return Data("malformed".utf8) }
            if url == NOAA.Feed.scales.url {
                return Data("""
                    {"0":{"DateStamp":"2026-12-01","TimeStamp":"00:00:00",
                          "R":{"Scale":null},"S":{"Scale":"9"},"G":{}}}
                    """.utf8)
            }
            if url == NOAA.bulletinURL {
                return Data(#"[{"product_id":"K04W","issue_datetime":"?","message":"ALERT: Unknown date"}]"#.utf8)
            }
            if url == NOAA.Feed.wind.url { return Data(#"[{"time_tag":"\#(time)","proton_speed":520}]"#.utf8) }
            return fixtures[url]!
        }
        await partial.loadCache()
        precondition(partial.snapshot.weather.wind?.value == 411)
        await partial.refresh()
        precondition(partial.failed == [.data(.field), .index(.kp), .data(.scales), .bulletins])
        precondition(partial.snapshot.weather.scales?.S.number == 2)
        precondition(partial.snapshot.weather.wind?.value == 520)
        for feed in partial.failed { precondition(partial.snapshot.lastSuccess[feed] == first.lastSuccess[feed]) }

        let offline = PhoneSpaceWeatherStore(cacheURL: cache) { _ in throw URLError(.notConnectedToInternet) }
        await offline.loadCache()
        precondition(offline.failed == partial.failed)
        await offline.refresh()
        precondition(offline.failed.count == 9 && offline.snapshot.lastSuccess == partial.snapshot.lastSuccess)
        precondition(offline.snapshot.weather.wind?.value == 520 && offline.snapshot.weather.field?.value == -2.1)
        precondition(offline.snapshot.kp?.value == 3.33 && offline.snapshot.bulletins.map(\.id) == first.bulletins.map(\.id))

        let (started, signal) = AsyncStream<Void>.makeStream()
        let slow = PhoneSpaceWeatherStore(cacheURL: cache) { url in
            signal.yield()
            try await Task.sleep(for: .seconds(5))
            return fixtures[url]!
        }
        let task = Task { await slow.run() }
        for await _ in started { break }
        precondition(slow.refreshing && slow.snapshot.weather.wind?.value == 520)
        task.cancel()
        await task.value
        precondition(!slow.refreshing && slow.lastChecked == nil && slow.snapshot.lastSuccess == partial.snapshot.lastSuccess)

        // A valid empty bulletin list is different from an unreadable one.
        let empty = PhoneSpaceWeatherStore(cacheURL: cache) { url in
            url == NOAA.bulletinURL ? Data("[]".utf8) : fixtures[url]!
        }
        await empty.loadCache()
        await empty.refresh()
        precondition(empty.failed.isEmpty && empty.snapshot.bulletins.isEmpty)
        precondition(empty.snapshot.weather.wind?.value == 411)
        let checked = empty.lastChecked
        await empty.refresh()
        precondition(empty.lastChecked != checked, "Manual refresh must bypass the five-minute schedule")
        print("PASS: Nine NOAA feeds, UTC indices, charts, bulletin ordering, partial refresh, offline cache and cancellation.")
    }
}
