import SwiftUI

/// Capture the selected store when opening, so switching radios cannot relabel its history.
@MainActor struct APRSSentBeaconHistoryButton: View {
    @ObservedObject var store: APRSSentBeaconHistoryStore
    var currentCallsign: String?
    @State private var presented: Presentation?
    private struct Presentation: Identifiable {
        let id = UUID()
        let store: APRSSentBeaconHistoryStore
        let callsign: String?
    }
    var body: some View {
        if store.namespace.hasPrefix("usb:unselected:") {
            Text("Select a USB packet radio to view its saved sent-beacon history.")
                .font(.caption).foregroundStyle(.secondary)
        } else if store.namespace == "rf.usb.unassigned" || store.namespace.hasPrefix("rf.kenwood.bluetooth.unassigned") {
            Text("Connect this radio once to load its saved sent-beacon history.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Button("Sent Beacon History & Export…", systemImage: "clock.arrow.circlepath") {
                presented = .init(store: store, callsign: currentCallsign)
            }
            .sheet(item: $presented) { selected in
                APRSSentBeaconHistoryView(store: selected.store, currentCallsign: selected.callsign)
            }
        }
    }
}
