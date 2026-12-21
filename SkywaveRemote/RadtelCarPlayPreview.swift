import MapKit
import SwiftUI

@MainActor struct RadtelCarPlayPreview: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var receiver: RadtelAPRS
    @AppStorage(RadtelTripOptions.groupKey) private var group = RadtelTripOptions.Group.trip
    @AppStorage(RadtelTripOptions.ageKey) private var age = APRSMapFilter.MaximumAge.minutes30
    @AppStorage(RadtelTripOptions.sortKey) private var sort = RadtelTripOptions.Sort.newest
    @StateObject private var location = RadtelTripLocation()
    @State private var pageIndex = 0

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 15)) { tick in
                let options = RadtelTripOptions(group: group, age: age, sort: sort)
                let trip = receiver.trip(options: options, now: .now, fix: location.fix)
                let page = trip?.page(pageIndex)
                let locating = scenePhase == .active && sort == .nearest && trip != nil
                List {
                    Section {
                        Label(receiver.radio?.name ?? "Radtel", systemImage: "radio")
                        LabeledContent("Bluetooth KISS", value: receiver.phase.rawValue)
                        if trip != nil {
                            LabeledContent("Packets this session", value: "\(receiver.packetCount)")
                        }
                    } footer: {
                        Text("Start Bluetooth KISS while parked, then open Skywave Remote in CarPlay. Choose Trip map to see positions from this session.")
                    }

                    Section {
                        Picker("Show", selection: $group) {
                            ForEach(RadtelTripOptions.Group.allCases, id: \.self) { Text($0.rawValue) }
                        }
                        sortOptions(trip)
                        Picker("Time window", selection: $age) {
                            ForEach(RadtelTripOptions.ages) { Text($0.label).tag($0) }
                        }
                    } footer: {
                        Text("Choose All Stations for every type or Trip stations for vehicles, weather stations and favorites. These choices affect only this preview and CarPlay.")
                    }

                    if let trip {
                        Section {
                            LabeledContent("Stations heard", value: "\(trip.stationsHeard)")
                            LabeledContent("Valid positions", value: "\(trip.validPositions)")
                            LabeledContent("Matching filter", value: "\(trip.pins.count)")
                            LabeledContent("Favorites heard", value: "\(trip.heardFavorites.count) of \(trip.favoriteCount)")
                        } header: {
                            Text("Last \(options.age.label) of this session")
                        } footer: {
                            Text("Each station counts once. Messages and status packets count as heard, but only a recent position can put a station on the map.")
                        }
                    }

                    Section {
                        if let page, !page.items.isEmpty {
                            mapRows(page)
                        } else {
                            ContentUnavailableView(trip == nil ? "No active radio" : "No matching positions",
                                systemImage: "map", description: Text(trip == nil
                                    ? "Start Bluetooth KISS on the Radtel page before your trip."
                                    : trip?.validPositions == 0 ? "Wait for a position report or try a longer time window."
                                    : "Choose All Stations to include every station type."))
                        }
                    } header: {
                        Text("Trip map · \(page?.range ?? "0 of 0")")
                    } footer: {
                        Text("CarPlay shows up to \(RadtelTrip.pinLimit) positions in view. Times show when your radio received each position. Pairing and transmit controls stay on iPhone.")
                    }
                }
                .onChange(of: tick.date) { _, _ in location.refresh(active: locating) }
                .onChange(of: locating, initial: true) { _, active in location.refresh(active: active) }
                .onChange(of: options) { _, _ in pageIndex = 0 }
                .onChange(of: receiver.connectionID) { _, _ in pageIndex = 0 }
                .onChange(of: trip?.effectiveSort) { _, _ in pageIndex = 0 }
                .onChange(of: page?.index) { _, index in pageIndex = index ?? 0 }
            }
            .onDisappear { location.refresh(active: false) }
            .navigationTitle("CarPlay Preview").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    @ViewBuilder private func sortOptions(_ trip: RadtelTrip?) -> some View {
        Picker("Sort", selection: $sort) {
            ForEach(RadtelTripOptions.Sort.allCases, id: \.self) { Text($0.rawValue) }
        }
        .pickerStyle(.segmented)
        if sort == .nearest {
            if location.authorization == .notDetermined {
                Button("Allow location for Nearest") { location.requestAccess() }
            } else if !location.allowed {
                Text("Using Newest. Allow location for Skywave Remote in iPhone Settings to sort by distance.")
            } else if trip?.effectiveSort == .newest {
                Text("Using Newest until a recent iPhone location is available.")
            }
        }
    }

    @ViewBuilder private func mapRows(_ page: RadtelTripPage<RadtelTrip.Pin>) -> some View {
        Map {
            ForEach(page.items) { pin in
                Marker(pin.id, systemImage: pin.icon, coordinate: .init(
                    latitude: pin.position.latitude, longitude: pin.position.longitude))
                    .tint(pin.favorite ? .orange : pin.kind == .weather ? .teal : .blue)
            }
        }
        .id(page.items.map(\.id))
        .frame(height: 235).listRowInsets(EdgeInsets())
        if let title = page.buttonTitle {
            Button { pageIndex = page.nextIndex } label: {
                Label(title, systemImage: page.nextIndex == 0 ? "arrow.uturn.backward" : "arrow.right")
            }
        }
        ForEach(page.items) { pin in
            LabeledContent {
                if let distance = pin.distance { Text(distance) }
                Text(pin.heard, style: .time).monospacedDigit()
            } label: {
                Label(pin.id, systemImage: pin.icon)
            }
        }
    }
}
