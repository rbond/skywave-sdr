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
    private let sort = CPListItem(text: "Sort", detailText: nil, image: UIImage(systemName: "arrow.up.arrow.down"))
    private let location = RadtelTripLocation()
    private var locationChanges: AnyCancellable?
    private var inBackground = false
    private weak var stationList: CPListTemplate?
    private var pageIndex = 0
    private var changes: AnyCancellable?
    private var timer: AnyCancellable?
    private var connection: UUID?
    private weak var map: CPPointOfInterestTemplate?
    private var region: MKCoordinateRegion?
    private var snapshot: RadtelTrip?
    private var displayed: [RadtelTrip.Pin] = []
    private var refreshedAt: ContinuousClock.Instant?
    private var options: RadtelTripOptions { .init(defaults: .standard) }
    private var receiver: RadtelAPRS? { manager.tripReceiver(defaults: .standard) }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController) {
        controller = interfaceController
        inBackground = scene.activationState == .background
        openMap.accessoryType = .disclosureIndicator
        openMap.handler = { [weak self] _, done in self?.showMap(); done() }
        status.accessoryType = .none
        favorites.accessoryType = .none
        stations.accessoryType = .disclosureIndicator
        stations.handler = { [weak self] _, done in self?.showStations(); done() }
        sort.accessoryType = .disclosureIndicator
        sort.handler = { [weak self] _, done in
            guard let self else { done(); return }
            choose("Sort", choices: RadtelTripOptions.Sort.allCases.map { ($0.rawValue, $0.rawValue) },
                   selected: options.sort.rawValue, key: RadtelTripOptions.sortKey)
            done()
        }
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
        root.updateSections([CPListSection(items: [status, stations, openMap, sort, group, age, favorites])])
        refresh()
        interfaceController.setRootTemplate(root, animated: false, completion: nil)

        // Reevaluate the fallback as soon as a fix arrives or access is lost.
        locationChanges = location.$fix.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.refresh()
        }
        // Remove expired connections promptly, without redrawing on every BLE notification.
        changes = manager.$revision.sink { [weak self] _ in
            guard let self else { return }
            let radio = receiver
            if connection != (radio?.connected == true ? radio?.connectionID : nil) { refresh() }
        }
        timer = Timer.publish(every: 12, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.refresh() }
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        locationChanges = nil
        changes = nil
        timer = nil
        controller = nil
        connection = nil
        clearBrowser()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        inBackground = true
        location.refresh(active: false)
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        inBackground = false
        refresh()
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
        let browsing = (map != nil && controller?.topTemplate === map)
            || (stationList != nil && controller?.topTemplate === stationList)
        location.refresh(active: !inBackground && browsing && options.sort == .nearest && radio?.connected == true)
        let trip = radio?.trip(options: options, now: .now, fix: location.fix)
        if connection != radio?.connectionID || trip == nil {
            if browsing {
                controller?.popToRootTemplate(animated: false, completion: nil)
            }
            clearBrowser()
            connection = trip == nil ? nil : radio?.connectionID
        }
        stations.isEnabled = (trip?.stationsHeard ?? 0) > 0
        sort.setDetailText(options.sort == .nearest && !location.allowed
            ? "Nearest · Allow location on iPhone" : options.sort.rawValue)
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
        let limit = trip.pins.count > RadtelTrip.pinLimit ? " · \(RadtelTrip.pinLimit) per page" : ""
        openMap.setDetailText(trip.validPositions == 0 ? "Waiting for positions" :
            "Filter · \(trip.pins.count) of \(trip.validPositions)\(limit)")
        guard browsing, let snapshot, let refreshedAt else { return }
        let changed = snapshot.options != options || snapshot.effectiveSort != trip.effectiveSort
        // Keep a stable snapshot between refreshes so Next cannot skip a station
        // just because a new packet arrived or the vehicle moved.
        guard changed || refreshedAt.duration(to: .now) >= .seconds(60) else { return }
        if changed { pageIndex = 0 }
        self.snapshot = trip
        self.refreshedAt = .now
        if let map { updateMap(map) }
        if let stationList { updateStations(stationList) }
    }

    private func beginBrowsing() -> RadtelTrip? {
        guard !inBackground, let radio = receiver, radio.connected, connection == radio.connectionID else {
            refresh()
            return nil
        }
        clearBrowser()
        let options = options
        location.refresh(active: options.sort == .nearest)
        guard let trip = radio.trip(options: options, now: .now, fix: location.fix) else { refresh(); return nil }
        snapshot = trip
        refreshedAt = .now
        return trip
    }

    private func showStations() {
        guard let trip = beginBrowsing(), !trip.stations.isEmpty else { refresh(); return }
        let list = CPListTemplate(title: "Stations heard", sections: [])
        stationList = list
        updateStations(list)
        controller?.pushTemplate(list, animated: true, completion: nil)
    }

    private func updateStations(_ list: CPListTemplate) {
        guard let snapshot else { return }
        let size = min(RadtelTrip.pinLimit, CPListTemplate.maximumItemCount)
        let page = RadtelTripPage(snapshot.stations, index: pageIndex, size: size)
        pageIndex = page.index
        let rows = page.items.map { station in
            let time = station.lastHeard.formatted(date: .omitted, time: .shortened)
            let detail = station.pin?.distance ?? (station.pin == nil ? "No recent position" : "Valid position")
            let item = CPListItem(text: station.id, detailText: "\(time) · \(detail)",
                                  image: UIImage(systemName: station.pin?.icon ?? "radio"))
            item.accessoryType = .none
            return item
        }
        let header = rows.isEmpty ? "No stations in this window" : "\(sortTitle) · \(page.range)"
        list.updateSections([CPListSection(items: rows, header: header, sectionIndexTitle: nil)])
        list.trailingNavigationBarButtons = pageButtons(page)
    }

    private func showMap() {
        guard let trip = beginBrowsing(), !trip.pins.isEmpty else { refresh(); return }
        let page = trip.page(0)
        displayed = page.items
        let template = CPPointOfInterestTemplate(title: mapTitle(page), pointsOfInterest: displayed.map(point),
                                                 selectedIndex: NSNotFound)
        template.pointOfInterestDelegate = self
        map = template
        template.trailingNavigationBarButtons = pageButtons(page)
        controller?.pushTemplate(template, animated: true, completion: nil)
    }

    private func pageButtons<Item>(_ page: RadtelTripPage<Item>) -> [CPBarButton] {
        guard let title = page.buttonTitle else { return [] }
        let next = page.nextIndex
        return [CPBarButton(title: title) { [weak self] _ in
            guard let self, let snapshot, let radio = receiver, radio.connected,
                  radio.connectionID == connection, snapshot.options == options else { self?.refresh(); return }
            pageIndex = next
            if let map { updateMap(map) }
            if let stationList { updateStations(stationList) }
        }]
    }

    private func clearBrowser() {
        location.refresh(active: false)
        stationList = nil
        pageIndex = 0
        map?.pointOfInterestDelegate = nil
        map?.setPointsOfInterest([], selectedIndex: NSNotFound)
        map = nil
        snapshot = nil
        refreshedAt = nil
        region = nil
        displayed = []
    }

    func pointOfInterestTemplate(_ template: CPPointOfInterestTemplate, didChangeMapRegion region: MKCoordinateRegion) {
        guard template === map, let snapshot else { return }
        // Repeated region callbacks for the same matches must not undo Next 12.
        let changed = snapshot.pins.contains { contains($0.position, in: self.region) != contains($0.position, in: region) }
        self.region = region
        guard changed else { return }
        pageIndex = 0
        updateMap(template)
    }

    private func contains(_ position: APRSPosition, in region: MKCoordinateRegion?) -> Bool {
        guard let region else { return true }
        let longitude = abs(position.longitude - region.center.longitude)
        return abs(position.latitude - region.center.latitude) <= region.span.latitudeDelta / 2
            && min(longitude, 360 - longitude) <= region.span.longitudeDelta / 2
    }

    private var sortTitle: String {
        guard let snapshot else { return "Trip" }
        return snapshot.effectiveSort == snapshot.options.sort ? snapshot.effectiveSort.rawValue : "Newest · No fix"
    }

    private func mapTitle(_ page: RadtelTripPage<RadtelTrip.Pin>) -> String {
        page.total == 0 ? "No positions in view" : "\(sortTitle) · \(page.range)"
    }

    private func updateMap(_ template: CPPointOfInterestTemplate) {
        guard let snapshot else { return }
        let page = snapshot.page(pageIndex) { contains($0, in: region) }
        pageIndex = page.index
        let title = mapTitle(page)
        if template.title != title { template.title = title }
        var buttons = pageButtons(page)
        if page.total < snapshot.pins.count {
            buttons.append(CPBarButton(title: "All areas") { [weak self] _ in
                guard let self, let map else { return }
                region = nil
                pageIndex = 0
                updateMap(map)
            })
        }
        template.trailingNavigationBarButtons = buttons
        let previous = displayed
        let index = template.selectedIndex
        displayed = page.items
        guard displayed != previous else { return }
        let selected = previous.indices.contains(index) ? previous[index].id : nil
        template.setPointsOfInterest(displayed.map(point), selectedIndex: displayed.firstIndex { $0.id == selected } ?? NSNotFound)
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
        let subtitle = [pin.label, pin.distance, time].compactMap { $0 }.joined(separator: " · ")
        return CPPointOfInterest(location: item, title: pin.id, subtitle: subtitle, summary: nil,
                                 detailTitle: pin.id, detailSubtitle: "Position heard at \(time)",
                                 detailSummary: "Radtel · Bluetooth KISS", pinImage: icon, selectedPinImage: icon)
    }
}
