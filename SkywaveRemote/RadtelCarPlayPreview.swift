import MapKit
import SwiftUI

@MainActor struct RadtelCarPlayPreview: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var receiver: RadtelAPRS
    @AppStorage(RadtelTripOptions.groupKey) private var group = RadtelTripOptions.Group.trip
    @AppStorage(RadtelTripOptions.ageKey) private var age = APRSMapFilter.MaximumAge.minutes30

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 15)) { _ in
                let options = RadtelTripOptions(group: group, age: age)
                let trip = receiver.trip(options: options, now: .now)
                let pins = trip?.visiblePins() ?? []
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
                        if pins.isEmpty {
                            ContentUnavailableView(trip == nil ? "No active radio" : "No matching positions",
                                systemImage: "map", description: Text(trip == nil
                                    ? "Start Bluetooth KISS on the Radtel page before your trip."
                                    : trip?.validPositions == 0 ? "Wait for a position report or try a longer time window."
                                    : "Choose All Stations to include every station type."))
                        } else {
                            Map {
                                ForEach(pins) { pin in
                                    Marker(pin.id, systemImage: pin.icon, coordinate: .init(
                                        latitude: pin.position.latitude, longitude: pin.position.longitude))
                                        .tint(pin.favorite ? .orange : pin.kind == .weather ? .teal : .blue)
                                }
                            }
                            .frame(height: 235).listRowInsets(EdgeInsets())
                            ForEach(pins) { pin in
                                LabeledContent {
                                    Text(pin.heard, style: .time).monospacedDigit()
                                } label: {
                                    Label(pin.id, systemImage: pin.icon)
                                }
                            }
                        }
                    } header: {
                        Text("Trip map · \(pins.count) of \(trip?.pins.count ?? 0)")
                    } footer: {
                        Text("CarPlay shows up to \(RadtelTrip.pinLimit) positions in view. Times show when your radio received each position. Pairing and transmit controls stay on iPhone.")
                    }
                }
            }
            .navigationTitle("CarPlay Preview").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
