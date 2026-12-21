import Combine
import CoreLocation

/// Read-only sorting input. Never starts beacon tracking, persists a fix or asks
/// for access from CarPlay. Only the explicit iPhone button may request permission.
@MainActor final class RadtelTripLocation: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    @Published private(set) var fix: RadtelTrip.Fix?
    private var requested: Date?
    private var active = false

    override init() {
        super.init()
        authorization = manager.authorizationStatus
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.delegate = self
    }

    var allowed: Bool { authorization == .authorizedWhenInUse || authorization == .authorizedAlways }

    func requestAccess() {
        if authorization == .notDetermined { manager.requestWhenInUseAuthorization() }
    }

    // Called by the existing dashboard/preview ticks. Allow a failed request to retry.
    func refresh(active: Bool, now: Date = .now) {
        self.active = active
        guard active, allowed else {
            if requested != nil { manager.stopUpdatingLocation(); requested = nil }
            if fix != nil { fix = nil }
            return
        }
        if let requested, now.timeIntervalSince(requested) < 30 { return }
        if requested == nil, let cached = manager.location { accept(cached) }
        requested = now
        manager.requestLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorization = manager.authorizationStatus
        refresh(active: active)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard active, allowed, let location = locations.last else { return }
        accept(location)
    }

    private func accept(_ location: CLLocation) {
        let value = RadtelTrip.Fix(position: .init(latitude: location.coordinate.latitude,
                                                  longitude: location.coordinate.longitude),
                                  time: location.timestamp, accuracy: location.horizontalAccuracy)
        if value.recent(at: .now) != nil { fix = value }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if (error as? CLError)?.code == .denied { fix = nil }
    }
}
