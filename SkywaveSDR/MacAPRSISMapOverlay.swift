import Combine
import Foundation
import SwiftUI

/// A passive window-owned snapshot of the app-owned Internet receiver. It never
/// starts a connection or replays packets through a radio's receive machinery.
@MainActor final class MacAPRSISMapOverlay: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var history = APRSStationHistory()
    @Published private(set) var lastSubmittedBeacon: APRSSubmittedBeacon?
    @Published private(set) var status = ""
    private let service: MacAPRSISService
    private var observation: AnyCancellable?
    private var refresh: Task<Void, Never>?
    private var generation = UUID()

    init(service: MacAPRSISService) { self.service = service }
    deinit { refresh?.cancel() }

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        generation = UUID()
        refresh?.cancel(); refresh = nil
        observation = nil
        enabled = value
        if value {
            capture()
            observation = service.objectWillChange.sink { [weak self] _ in self?.scheduleCapture() }
        } else {
            history = APRSStationHistory(); lastSubmittedBeacon = nil; status = ""
        }
    }

    func mappedStations(radio: APRSStationHistory, filter: APRSMapFilter, at date: Date) -> [APRSStationHistory.Station] {
        APRSMapOverlay.mappedStations(radio: radio, internet: enabled ? history : nil, filter: filter, at: date)
    }

    func mappedSubmittedBeacon(radio: APRSStationHistory, filter: APRSMapFilter, at date: Date) -> APRSSubmittedBeacon? {
        guard enabled, let beacon = lastSubmittedBeacon else { return nil }
        let latest = [radio.stations[beacon.source]?.positionAt, history.stations[beacon.source]?.positionAt].compactMap { $0 }.max()
        return filter.submittedBeacon(beacon, latestReceivedAt: latest, at: date)
    }

    private func scheduleCapture() {
        guard enabled, refresh == nil else { return }
        let token = generation
        // objectWillChange precedes the actual mutation. Coalesce packet bursts
        // and read the completed value on the next main-actor scheduling turn.
        refresh = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard let self, self.enabled, self.generation == token else { return }
            self.refresh = nil
            self.capture()
        }
    }
    private func capture() {
        guard enabled else { return }
        history = service.tools.history
        lastSubmittedBeacon = service.submittedBeacon
        if service.client.connected {
            status = "APRS-IS connected · \(history.stations.count) retained Internet stations"
        } else if service.client.running {
            status = "APRS-IS connecting / recovering · showing saved Internet positions"
        } else if history.stations.isEmpty {
            status = "APRS-IS disconnected · open APRS-IS to connect the Internet feed"
        } else {
            status = "APRS-IS disconnected · showing saved Internet positions"
        }
    }
}

/// Each radio window owns its toggle. Managing the listener is an explicit
/// navigation action; changing this switch only changes the displayed layer.
struct MacAPRSISOverlayControls: View {
    @Binding var isOn: Bool
    @ObservedObject var overlay: MacAPRSISMapOverlay
    var sample = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle("Show APRS-IS", isOn: $isOn).toggleStyle(.checkbox).fixedSize()
                    .disabled(sample)
                    .help("Overlay retained Internet positions. The radio connection and transmit route stay independent.")
                if isOn, !sample {
                    Text(overlay.status).foregroundStyle(.secondary)
                    Spacer()
                    Button("Manage APRS-IS…") { openWindow(id: "aprs-is-map") }
                }
            }
            if isOn, !sample {
                Label("Globe badges mark Internet positions. Input and age filters apply to the combined map.", systemImage: "globe")
                    .foregroundStyle(.secondary)
            }
            if sample { Text("Sample positions are displayed without the Internet overlay.").foregroundStyle(.secondary) }
        }.font(.caption)
    }
}

struct MacAPRSOverlayMapIcon: View {
    let station: APRSStationHistory.Station
    let isSelected: Bool

    var body: some View {
        APRSStationMapIcon(symbol: station.positionSymbol, isWeather: station.weather != nil, isSelected: isSelected)
            .overlay(alignment: .bottomTrailing) {
                if station.positionReceivedVia?.kind == .aprsIS {
                    Image(systemName: "globe").font(.caption2.weight(.semibold))
                        .foregroundStyle(.purple).padding(2)
                        .background(.background, in: Circle())
                        .overlay { Circle().strokeBorder(.purple.opacity(0.5), lineWidth: 1) }
                        .offset(x: 3, y: 3)
                }
            }
            .accessibilityLabel("\(station.id), \(station.positionSymbol.flatMap { APRSSymbol(rawValue: $0) }?.accessibilityDescription ?? "APRS symbol not recorded"), position input: \(station.positionReceivedVia?.label ?? "not recorded")")
    }
}
