import Foundation
import Combine
import CoreLocation

struct RadioLocation: Sendable, Equatable {
    let latitude: Double
    let longitude: Double
    var label: String
    var countyQuery: String? = nil
}
@MainActor
final class NearbyLocation: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    @Published var fix: RadioLocation?
    @Published var status="Choose Use My Location, or enter a city/ZIP."
    @Published var busy=false
    private let manager=CLLocationManager()
    private let geocoder=CLGeocoder()
    private var waiting=false
    private var timeout: Task<Void,Never>?
    override init() {
        super.init(); manager.delegate=self
        manager.desiredAccuracy=kCLLocationAccuracyKilometer
    }
    func useCurrent() {
        guard !busy else { return }
        busy=true; waiting=true; status="Requesting macOS location…"
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedAlways,.authorizedWhenInUse: manager.requestLocation()
        default: finishError("Location access is unavailable. Enable it in System Settings, or enter a city/ZIP.")
        }
        timeout=Task { [weak self] in
            try? await Task.sleep(for:.seconds(30))
            guard !Task.isCancelled,let self,self.waiting else { return }
            self.finishError("Location timed out. Try a city or ZIP instead.")
        }
    }
    func locate(_ text: String) {
        guard !busy,!text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return }
        busy=true; status="Looking up place with Apple…"
        geocoder.geocodeAddressString(text) { [weak self] places,error in
            Task { @MainActor in
                guard let self else { return }
                guard let place=places?.first,let location=place.location else { self.finishError(error?.localizedDescription ?? "Place not found"); return }
                self.fix=self.resolvedLocation(location, place: place)
                self.status="Location ready"; self.busy=false
            }
        }
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard waiting else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways,.authorizedWhenInUse: manager.requestLocation()
        case .denied,.restricted: finishError("Location permission was declined. You can enter a city or ZIP instead.")
        default: break
        }
    }
    func locationManager(_ manager: CLLocationManager,didUpdateLocations locations:[CLLocation]) {
        guard waiting,let location=locations.last,location.horizontalAccuracy>=0,abs(location.timestamp.timeIntervalSinceNow)<120 else { return }
        waiting=false; timeout?.cancel(); manager.stopUpdatingLocation()
        fix=RadioLocation(latitude:location.coordinate.latitude,longitude:location.coordinate.longitude,label:"Approximate macOS location")
        status="Identifying place with Apple…"
        geocoder.reverseGeocodeLocation(location) { [weak self] places,_ in
            Task { @MainActor in
                guard let self else { return }
                if let place=places?.first { self.fix=self.resolvedLocation(location, place: place) }
                self.status="Location ready"; self.busy=false
            }
        }
    }
    func locationManager(_ manager: CLLocationManager,didFailWithError error:Error) { finishError(error.localizedDescription) }
    private func resolvedLocation(_ location: CLLocation, place: CLPlacemark) -> RadioLocation {
        let label = [place.locality, place.subAdministrativeArea, place.administrativeArea, place.isoCountryCode]
            .compactMap { $0 }.joined(separator: ", ")
        var result = RadioLocation(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude, label: label)
        if place.isoCountryCode == "US", let county = place.subAdministrativeArea, let state = place.administrativeArea {
            result.countyQuery = "\(county), \(state)"
        }
        return result
    }
    private func finishError(_ text:String) {
        waiting=false; busy=false; status=text; timeout?.cancel(); manager.stopUpdatingLocation()
    }
}
