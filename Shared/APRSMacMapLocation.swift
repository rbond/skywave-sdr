#if os(macOS)
import Combine
import Foundation

/// A map owns its location request. It never reads or updates a radio, feed,
/// beacon draft or persisted position, and starts only after an explicit action.
@MainActor final class APRSMacMapLocation: ObservableObject {
    @Published private(set) var requesting = false
    @Published private(set) var fix: APRSPositionFix?
    @Published private(set) var problem: String?

    private let provider: any APRSDevicePositionTracking
    private let now: () -> Date
    private let clock: () -> ContinuousClock.Instant
    private let timeout: Duration
    private var deadline: ContinuousClock.Instant?
    private var generation: UUID?
    private var completion: (@MainActor (APRSPosition) -> Void)?
    private var timer: Task<Void, Never>?

    init(provider: (any APRSDevicePositionTracking)? = nil,
         now: @escaping () -> Date = Date.init,
         clock: @escaping () -> ContinuousClock.Instant = { .now },
         timeout: Duration = .seconds(20)) {
        self.provider = provider ?? APRSDevicePosition()
        self.now = now; self.clock = clock; self.timeout = timeout
    }

    isolated deinit {
        timer?.cancel()
        provider.stop()
    }

    var hasFreshFix: Bool {
        guard let fix, let deadline, clock() < deadline else { return false }
        return valid(fix)
    }

    func request(_ center: @escaping @MainActor (APRSPosition) -> Void) {
        cancel(); problem = nil
        if hasFreshFix, let fix {
            center(.init(latitude: fix.latitude, longitude: fix.longitude))
            return
        }
        let token = UUID()
        generation = token; requesting = true; completion = center
        timer = Task { [weak self, timeout] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self, self.generation == token else { return }
            self.fail("No recent Mac location arrived. Check Location Services in System Settings, then try again.")
        }
        provider.start { [weak self] result in
            guard let self, self.requesting, self.generation == token else { return }
            switch result {
            case .success(let value):
                guard self.valid(value) else {
                    self.fail("The Mac location is out of date or unavailable. Try again for a recent location.")
                    return
                }
                // Repeating an old fix cannot renew its monotonic cache lifetime.
                if let fix = self.fix, fix.provider == value.provider,
                   fix.timestamp == value.timestamp,
                   fix.latitude == value.latitude, fix.longitude == value.longitude {
                    guard let deadline = self.deadline, self.clock() < deadline else {
                        self.fail("The Mac location is out of date. Try again for a recent location.")
                        return
                    }
                } else {
                    let age = max(0, max(self.now().timeIntervalSince(value.timestamp),
                                         self.now().timeIntervalSince(value.receivedAt)))
                    self.deadline = self.clock().advanced(by: .seconds(max(0, 120 - age)))
                }
                self.fix = value
                let action = self.completion
                self.cancel()
                action?(.init(latitude: value.latitude, longitude: value.longitude))
            case .failure(let error):
                if error is APRSPositionAccessError {
                    self.fail("Mac location access is unavailable. Allow Skywave in System Settings → Privacy & Security → Location Services, then try again.")
                } else {
                    self.fail("Mac location is unavailable right now. Try again, or continue using the map controls.")
                }
            }
        }
    }

    func cancel() {
        let wasRequesting = requesting
        generation = nil; completion = nil; requesting = false
        timer?.cancel(); timer = nil
        if wasRequesting { provider.stop() }
    }

    private func valid(_ value: APRSPositionFix) -> Bool {
        value.source == .device && value.latitude.isFinite && value.longitude.isFinite
            && (-90...90).contains(value.latitude) && (-180...180).contains(value.longitude)
            && value.timeProblem(at: now()) == nil
    }

    private func fail(_ message: String) {
        cancel(); problem = message
    }
}
#endif
