import Foundation
import CoreLocation

@MainActor enum SatelliteTimeZone {
    static func resolve(_ observer: SatelliteObserver) async throws -> String {
        guard observer.valid else { throw SatellitePlannerError.invalid("Enter valid coordinates before determining the time zone.") }
        let geocoder = CLGeocoder()
        let places = try await geocoder.reverseGeocodeLocation(CLLocation(latitude: observer.latitude, longitude: observer.longitude))
        try Task.checkCancellation()
        guard let zone = places.first?.timeZone else { throw SatellitePlannerError.invalid("Could not determine this location’s time zone. Choose it in Observing Location, or use UTC.") }
        return zone.identifier
    }
}

extension SatellitePlannerStore {
    /// A saved observer is immutable geometrically; a resolved time zone may be
    /// filled in later without changing the pass instants, bearings or Doppler.
    func observerForDisplay(_ observer: SatelliteObserver) -> SatelliteObserver {
        var result = observer
        if let current = library.observer, current.sameSite(as: observer), let identifier = current.timeZoneIdentifier {
            result.timeZoneIdentifier = identifier
            return result
        }
        if result.timeZoneIdentifier == nil {
            result.timeZoneIdentifier = library.savedLocations.first { $0.observer.sameSite(as: observer) && $0.observer.timeZoneIdentifier != nil }?.observer.timeZoneIdentifier
        }
        if result.timeZoneIdentifier == nil {
            result.timeZoneIdentifier = library.saved.first { $0.observer.sameSite(as: observer) && $0.observer.timeZoneIdentifier != nil }?.observer.timeZoneIdentifier
        }
        return result
    }

    func resolveTimeZoneIfNeeded(for observer: SatelliteObserver?) async {
        guard let observer, observer.timeZoneIdentifier == nil else { return }
        if let known = observerForDisplay(observer).timeZoneIdentifier {
            do { try setTimeZone(known, for: observer) } catch { message = error.localizedDescription }
            return
        }
        do {
            let identifier = try await SatelliteTimeZone.resolve(observer)
            try Task.checkCancellation()
            try setTimeZone(identifier, for: observer)
        } catch {
            if !Task.isCancelled {
                message = "Location time zone could not be determined. Times use UTC until you choose a time zone in Observing Location."
            }
        }
    }
}
