import Foundation

@MainActor private final class FixturePosition: APRSDevicePositionTracking {
    typealias Update = @MainActor (Result<APRSPositionFix, Error>) -> Void
    private(set) var callbacks: [Update] = []
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var active = false
    func start(_ update: @escaping Update) {
        starts += 1; active = true; callbacks.append(update)
    }
    func stop() { stops += 1; active = false }
    func emit(_ result: Result<APRSPositionFix, Error>, at index: Int? = nil) {
        callbacks[index ?? callbacks.count - 1](result)
    }
}

@MainActor private final class FixtureClock {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
    var instant = ContinuousClock.now
    func advance(_ seconds: Double) {
        date.addTimeInterval(seconds); instant = instant.advanced(by: .seconds(seconds))
    }
    func fix(latitude: Double = 35, longitude: Double = -79, age: Double = 0,
             source: APRSPositionSource = .device, accuracy: Double? = 5) throws -> APRSPositionFix {
        try .init(source: source, provider: "fixture-mac", latitude: latitude, longitude: longitude,
                  timestamp: date.addingTimeInterval(-age), receivedAt: date, accuracy: accuracy)
    }
    func model(_ provider: FixturePosition, timeout: Duration = .seconds(20)) -> APRSMacMapLocation {
        .init(provider: provider, now: { self.date }, clock: { self.instant }, timeout: timeout)
    }
}

@main @MainActor struct MacMapLocationChecks {
    static var count = 0
    static func check(_ value: @autoclosure () -> Bool, _ message: String) {
        precondition(value(), message); count += 1
    }

    static func main() async throws {
        let clock = FixtureClock(), provider = FixturePosition()
        let model = clock.model(provider)
        var centers: [APRSPosition] = []
        check(!model.requesting && model.fix == nil && model.problem == nil && !model.hasFreshFix,
              "A new map has no fabricated device location or pending request")
        check(provider.starts == 0 && provider.stops == 0, "Constructing a map does not observe location")
        model.cancel()
        check(provider.stops == 0, "Cancelling an idle map has no provider activity")
        model.request { position in
            check(!model.requesting && !provider.active, "A one-shot request stops the provider before moving the map")
            centers.append(position)
        }
        check(model.requesting && provider.starts == 1 && provider.active, "Only an explicit request starts location")
        let first = try clock.fix(accuracy: 25_000)
        provider.emit(.success(first))
        check(centers == [.init(latitude: 35, longitude: -79)] && model.fix == first,
              "A valid approximate Mac fix can center a browsing map without transmit accuracy requirements")
        check(!model.requesting && provider.stops == 1 && model.hasFreshFix && model.problem == nil,
              "Success ends observation and retains only an in-memory fresh cache")
        provider.emit(.success(try clock.fix(latitude: 36)), at: 0)
        check(centers.count == 1 && model.fix == first, "Additional callbacks from a completed request cannot move the map")
        clock.advance(1)
        model.request { centers.append($0) }
        check(centers.count == 2 && provider.starts == 1 && !provider.active,
              "A fresh cached fix is reused without another provider start")
        model.cancel(); model.request { centers.append($0) }
        check(centers.count == 3 && provider.starts == 1, "Cancelling preserves a still-fresh cached fix")
        clock.advance(120)
        check(!model.hasFreshFix, "Wall and monotonic cache age cannot exceed two minutes")
        model.request { centers.append($0) }
        check(provider.starts == 2 && model.requesting, "An expired cache requires a new explicit request")
        provider.emit(.success(try clock.fix(latitude: 37)), at: 0)
        check(centers.count == 3 && model.requesting, "An old callback cannot satisfy a newer request")
        provider.emit(.success(try clock.fix(latitude: 37)))
        check(centers.last == .init(latitude: 37, longitude: -79) && provider.stops == 2,
              "The current request accepts and centers its own fresh fix")

        let monotonicClock = FixtureClock(), monotonicProvider = FixturePosition()
        let monotonic = monotonicClock.model(monotonicProvider)
        var monotonicCenters = 0
        let accepted = try monotonicClock.fix(age: 110)
        monotonic.request { _ in monotonicCenters += 1 }
        monotonicProvider.emit(.success(accepted))
        monotonicClock.instant = monotonicClock.instant.advanced(by: .seconds(11))
        monotonicClock.date.addTimeInterval(-5)
        check(!monotonic.hasFreshFix, "An already-aged fix gets only its remaining monotonic cache lifetime")
        monotonic.request { _ in monotonicCenters += 1 }
        monotonicProvider.emit(.success(accepted))
        check(monotonicCenters == 1 && !monotonic.requesting && monotonic.problem != nil,
              "Repeating an expired fix cannot renew its lifetime after a clock adjustment")

        let wallClock = FixtureClock(), wallProvider = FixturePosition()
        let wall = wallClock.model(wallProvider)
        wall.request { _ in }
        wallProvider.emit(.success(try wallClock.fix()))
        wallClock.date.addTimeInterval(121)
        check(!wall.hasFreshFix, "A wall-clock stale fix cannot remain cached when monotonic time is unchanged")

        for source in [APRSPositionSource.manual, .radio] {
            let fixture = FixturePosition(), isolated = clock.model(fixture)
            var received = false
            isolated.request { _ in received = true }
            fixture.emit(.success(try clock.fix(source: source)))
            check(!received && !isolated.requesting && isolated.problem != nil && fixture.stops == 1,
                  "A map location request never substitutes a manual or radio position")
        }
        for age in [121.0, -4] {
            let fixture = FixturePosition(), isolated = clock.model(fixture)
            var received = false
            isolated.request { _ in received = true }
            fixture.emit(.success(try clock.fix(age: age)))
            check(!received && !isolated.requesting && isolated.problem != nil && fixture.stops == 1,
                  "Stale and future fixes do not move the map")
        }

        let replacementProvider = FixturePosition(), replacement = clock.model(replacementProvider)
        var firstRequest = 0, secondRequest = 0
        replacement.request { _ in firstRequest += 1 }
        replacement.request { _ in secondRequest += 1 }
        check(replacementProvider.starts == 2 && replacementProvider.stops == 1 && replacementProvider.active,
              "Replacing a request leaves at most one location observation active")
        replacementProvider.emit(.success(try clock.fix()), at: 0)
        check(firstRequest == 0 && secondRequest == 0 && replacement.requesting,
              "A replaced request cannot invoke either map completion")
        replacement.cancel()
        replacementProvider.emit(.success(try clock.fix()), at: 1)
        check(firstRequest == 0 && secondRequest == 0 && !replacement.requesting && !replacementProvider.active,
              "Cancellation invalidates the pending completion before late callbacks")
        replacement.request { _ in secondRequest += 1 }
        replacementProvider.emit(.failure(APRSPositionAccessError.denied))
        check(replacement.problem?.contains("Location Services") == true && !replacement.requesting && secondRequest == 0,
              "Denied location has actionable System Settings guidance and leaves the map in place")
        replacement.request { _ in secondRequest += 1 }
        check(replacement.problem == nil && replacement.requesting, "Explicit retry clears the previous location problem")
        replacementProvider.emit(.failure(URLError(.notConnectedToInternet)))
        check(replacement.problem?.contains("Try again") == true && !replacement.requesting && !replacementProvider.active,
              "A provider failure ends observation with a retry-friendly message")

        let timeoutProvider = FixturePosition(), timeoutModel = clock.model(timeoutProvider, timeout: .milliseconds(15))
        var timeoutCenters = 0
        timeoutModel.request { _ in timeoutCenters += 1 }
        for _ in 0..<100 where timeoutModel.requesting { try await Task.sleep(for: .milliseconds(5)) }
        check(!timeoutModel.requesting && timeoutModel.problem?.contains("No recent Mac location") == true
              && timeoutProvider.stops == 1 && !timeoutProvider.active,
              "A provider that returns no fix times out and stops observation")
        timeoutProvider.emit(.success(try clock.fix()))
        check(timeoutCenters == 0, "A callback after timeout cannot unexpectedly recenter the map")
        timeoutModel.request { _ in timeoutCenters += 1 }
        timeoutProvider.emit(.success(try clock.fix()))
        try await Task.sleep(for: .milliseconds(30))
        check(timeoutCenters == 1 && timeoutModel.problem == nil && !timeoutModel.requesting,
              "A successful retry cancels its timeout instead of later replacing success with an error")

        let otherProvider = FixturePosition(), other = clock.model(otherProvider)
        other.request { _ in }
        check(other.requesting && !model.requesting && model.fix?.latitude == 37,
              "Separate map windows have independent request state and cached locations")
        model.cancel()
        check(other.requesting && otherProvider.active, "Cancelling one map leaves another map's location request active")
        other.cancel()

        let releasedProvider = FixturePosition()
        var released: APRSMacMapLocation? = clock.model(releasedProvider)
        weak let weakModel = released
        released?.request { _ in }
        released = nil
        for _ in 0..<100 where releasedProvider.active { await Task.yield() }
        check(weakModel == nil && !releasedProvider.active && releasedProvider.stops == 1,
              "Releasing an active map model cancels its timer and stops its own location provider")

        print("PASS: \(count) Mac APRS map location checks; explicit one-shot requests, bounded fresh caches, isolation, cancellation, errors, timeout and release. Fake providers only.")
    }
}
