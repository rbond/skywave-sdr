import CarPlay
import Combine
import MapKit

/// A read-only trip check for the iPhone's direct Bluetooth KISS connection.
/// The radio and the phone window own all connection and transmission decisions.
@MainActor final class RadtelCarPlayScene: UIResponder, CPTemplateApplicationSceneDelegate, CPPointOfInterestTemplateDelegate {
    private let manager = RadtelAPRSManager.shared
    private weak var controller: CPInterfaceController?
    private let root = CPListTemplate(title: "Radtel · Trip check", sections: [])
    private let status = CPListItem(text: "Radtel", detailText: nil, image: UIImage(systemName: "radio"))
    private let stations = CPListItem(text: "Stations heard", detailText: nil, image: UIImage(systemName: "antenna.radiowaves.left.and.right"))
    private let favorites = CPListItem(text: "Favorites", detailText: nil, image: UIImage(systemName: "star.fill"))
    private let openMap = CPListItem(text: "Trip map", detailText: nil, image: UIImage(systemName: "map.fill"))
    private let group = CPListItem(text: "Show", detailText: nil, image: UIImage(systemName: "line.3.horizontal.decrease.circle"))
    private let age = CPListItem(text: "Time window", detailText: nil, image: UIImage(systemName: "clock"))
    private var changes: AnyCancellable?
    private var timer: AnyCancellable?
    private var connection: UUID?
    private weak var map: CPPointOfInterestTemplate?
    private var region: MKCoordinateRegion?
    private var mapTrip: RadtelTrip?
    private var displayed: [RadtelTrip.Pin] = []
    private var refreshedAt: ContinuousClock.Instant?
    private var options: RadtelTripOptions { .init(defaults: .standard) }
    private var receiver: RadtelAPRS? { manager.tripReceiver(defaults: .standard) }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController) {
        controller = interfaceController
        openMap.accessoryType = .disclosureIndicator
        openMap.handler = { [weak self] _, done in self?.showMap(); done() }
        group.handler = { [weak self] _, done in
            guard let self else { done(); return }
            choose("Show", choices: RadtelTripOptions.Group.allCases.map { ($0.rawValue, $0.rawValue) },
                   selected: options.group.rawValue, key: RadtelTripOptions.groupKey)
            done()
        }
        age.handler = { [weak self] _, done in
            guard let self else { done(); return }
            choose("Time window", choices: RadtelTripOptions.ages.map { ($0.rawValue, $0.label) },
                   selected: options.age.rawValue, key: RadtelTripOptions.ageKey)
            done()
        }
        group.accessoryType = .disclosureIndicator
        age.accessoryType = .disclosureIndicator
        root.updateSections([CPListSection(items: [status, stations, openMap, group, age, favorites])])
        refresh()
        interfaceController.setRootTemplate(root, animated: false, completion: nil)

        // Remove expired connections promptly, without redrawing on every BLE notification.
        changes = manager.$revision.sink { [weak self] _ in
            guard let self else { return }
            let radio = receiver
            if connection != (radio?.connected == true ? radio?.connectionID : nil) { refresh() }
        }
        timer = Timer.publish(every: 12, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.refresh() }
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        changes = nil
        timer = nil
        controller = nil
        connection = nil
        clearMap()
    }

    private func choose(_ title: String, choices: [(String, String)], selected: String, key: String) {
        let items = choices.map { value, label in
            let item = CPListItem(text: label, detailText: nil,
                                  image: selected == value ? UIImage(systemName: "checkmark") : nil)
            item.handler = { [weak self] _, done in
                UserDefaults.standard.set(value, forKey: key)
                self?.refresh()
                self?.controller?.popToRootTemplate(animated: true, completion: nil)
                done()
            }
            return item
        }
        controller?.pushTemplate(CPListTemplate(title: title, sections: [CPListSection(items: items)]),
                                 animated: true, completion: nil)
    }

    private func refresh() {
        let radio = receiver
        let options = options
        let trip = radio?.trip(options: options, now: .now)
        if connection != radio?.connectionID || trip == nil {
            if let map, controller?.topTemplate === map {
                controller?.popToRootTemplate(animated: false, completion: nil)
            }
            clearMap()
            connection = trip == nil ? nil : radio?.connectionID
        }
        group.setDetailText(options.group.rawValue)
        age.setDetailText(options.age.label)
        status.setText(radio?.radio?.name ?? "Radtel offline")
        openMap.isEnabled = trip?.pins.isEmpty == false
        guard let radio, let trip else {
            status.setDetailText(radio?.phase.rawValue ?? "Start Bluetooth KISS on iPhone while parked.")
            stations.setText("Stations heard")
            stations.setDetailText("Waiting for radio")
            favorites.setText("Favorites")
            favorites.setDetailText("Waiting for radio")
            openMap.setDetailText("No active session")
            return
        }
        status.setDetailText("Bluetooth KISS · \(radio.packetCount) packets")
        stations.setText("Stations heard · \(trip.stationsHeard)")
        stations.setDetailText("Valid positions · \(trip.validPositions) · \(options.age.label)")
        favorites.setText("Favorites heard · \(trip.heardFavorites.count) of \(trip.favoriteCount)")
        favorites.setDetailText(trip.favoriteCount == 0 ? "Choose favorites on iPhone while parked" :
            trip.heardFavorites.isEmpty ? "None in the last \(options.age.label)" :
            trip.heardFavorites.prefix(3).joined(separator: " · "))
        let limit = trip.pins.count > RadtelTrip.pinLimit ? " · \(RadtelTrip.pinLimit) pins max" : ""
        openMap.setDetailText(trip.validPositions == 0 ? "Waiting for positions" :
            "Filter · \(trip.pins.count) of \(trip.validPositions)\(limit)")
        if let map, controller?.topTemplate === map,
           let refreshedAt, refreshedAt.duration(to: .now) >= .seconds(60) {
            mapTrip = trip
            self.refreshedAt = .now
            updateMap(map)
        }
    }

    private func showMap() {
        guard let radio = receiver, connection == radio.connectionID,
              let trip = radio.trip(options: options, now: .now), !trip.pins.isEmpty else { refresh(); return }
        clearMap()
        mapTrip = trip
        displayed = trip.visiblePins()
        refreshedAt = .now
        let template = CPPointOfInterestTemplate(title: mapTitle, pointsOfInterest: displayed.map(point),
                                                 selectedIndex: NSNotFound)
        template.pointOfInterestDelegate = self
        map = template
        controller?.pushTemplate(template, animated: true, completion: nil)
    }

    private func clearMap() {
        map?.pointOfInterestDelegate = nil
        map?.setPointsOfInterest([], selectedIndex: NSNotFound)
        map = nil
        mapTrip = nil
        refreshedAt = nil
        region = nil
        displayed = []
    }

    func pointOfInterestTemplate(_ template: CPPointOfInterestTemplate, didChangeMapRegion region: MKCoordinateRegion) {
        guard template === map else { return }
        self.region = region
        updateMap(template)
    }

    private var mapTitle: String {
        guard let mapTrip, !mapTrip.pins.isEmpty else { return "No matching positions" }
        return "Trip map · \(displayed.count) of \(mapTrip.pins.count)"
    }

    private func updateMap(_ template: CPPointOfInterestTemplate) {
        guard let mapTrip else { return }
        let pins = mapTrip.visiblePins { position in
            guard let region else { return true }
            let longitude = abs(position.longitude - region.center.longitude)
            return abs(position.latitude - region.center.latitude) <= region.span.latitudeDelta / 2
                && min(longitude, 360 - longitude) <= region.span.longitudeDelta / 2
        }
        // A station outside the viewport can change the total alone.
        let previous = displayed
        let index = template.selectedIndex
        displayed = pins
        if template.title != mapTitle { template.title = mapTitle }
        guard pins != previous else { return }
        let selected = previous.indices.contains(index) ? previous[index].id : nil
        template.setPointsOfInterest(pins.map(point), selectedIndex: pins.firstIndex { $0.id == selected } ?? NSNotFound)
    }

    private func point(_ pin: RadtelTrip.Pin) -> CPPointOfInterest {
        let coordinate = CLLocationCoordinate2D(latitude: pin.position.latitude, longitude: pin.position.longitude)
        let item: MKMapItem
        if #available(iOS 26, *) {
            item = MKMapItem(location: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude), address: nil)
        } else {
            item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        }
        item.name = pin.id
        let time = pin.heard.formatted(date: .omitted, time: .shortened)
        let icon = UIImage(systemName: pin.icon)
        return CPPointOfInterest(location: item, title: pin.id, subtitle: "\(pin.label) · \(time)", summary: nil,
                                 detailTitle: pin.id, detailSubtitle: "Position heard at \(time)",
                                 detailSummary: "Radtel · Bluetooth KISS", pinImage: icon, selectedPinImage: icon)
    }
}
