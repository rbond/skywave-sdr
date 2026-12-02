import CoreLocation
import Foundation

/// Foreground-use location only. Starting is an explicit user action; opening
/// a view never asks permission. No geocoding, persistence or background grant.
@MainActor final class APRSDevicePosition: NSObject, APRSDevicePositionTracking, @preconcurrency CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var update: (@MainActor (Result<APRSPositionFix, Error>) -> Void)?
    override init() {
        super.init(); manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = kCLDistanceFilterNone
        #if os(iOS)
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = false
        #endif
    }
    func start(_ update: @escaping @MainActor (Result<APRSPositionFix, Error>) -> Void) {
        stop(); self.update = update
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse: manager.startUpdatingLocation()
        default: fail()
        }
    }
    func stop() { update = nil; manager.stopUpdatingLocation() }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard update != nil else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: manager.startUpdatingLocation()
        case .denied, .restricted: fail()
        default: break
        }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let update, let value = locations.last else { return }
        do {
            let speed = value.speed >= 0 && value.speed <= 100 ? value.speed : nil
            let course = value.course >= 0 && value.course < 360 && (speed ?? 0) >= 2 ? value.course : nil
            let fix = try APRSPositionFix(source: .device, provider: "this-device", latitude: value.coordinate.latitude,
                longitude: value.coordinate.longitude, timestamp: value.timestamp, receivedAt: .now,
                accuracy: value.horizontalAccuracy, speed: speed, course: course)
            guard fix.timeProblem(at: .now) == nil else { throw APRSOperationError.invalid("Wait for a fresh device location.") }
            update(.success(fix))
        } catch { update(.failure(error)) }
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if (error as? CLError)?.code == .denied { fail() }
        else { update?(.failure(error)) }
    }
    private func fail() {
        let callback = update; stop()
        callback?(.failure(APRSPositionAccessError.denied))
    }
}
