import Combine
import Foundation

/// A map-owned, passive snapshot of the phone's app-owned Internet receiver.
/// Enabling, disabling or disposing of this model never connects, stops or
/// changes the service, a radio, a message route or any saved source history.
@MainActor final class PhoneAPRSISMapOverlay: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var history = APRSStationHistory()
    @Published private(set) var lastSubmittedBeacon: APRSSubmittedBeacon?
    @Published private(set) var status = ""
    private let service: PhoneAPRSISService
    private var observation: AnyCancellable?
    private var refresh: Task<Void, Never>?
    private var generation = UUID()

    init(service: PhoneAPRSISService? = nil) { self.service = service ?? .shared }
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

    func stations(radio: APRSStationHistory) -> [APRSStationHistory.Station] {
        APRSMapOverlay.stations(radio: radio, internet: enabled ? history : nil)
    }

    func mappedStations(radio: APRSStationHistory, filter: APRSMapFilter, at date: Date) -> [APRSStationHistory.Station] {
        APRSMapOverlay.mappedStations(radio: radio, internet: enabled ? history : nil, filter: filter, at: date)
    }

    /// Actual retained receptions for the selected packet inspector. Keep both
    /// input windows (up to 400 each), without changing or replaying either one.
    func receptionPackets(radio: APRSStationHistory) -> [APRSPacket] {
        var ids: Set<UUID> = []
        return (radio.recent + (enabled ? history.recent : [])).sorted {
            if $0.time != $1.time { return $0.time > $1.time }
            return $0.id.uuidString < $1.id.uuidString
        }.filter { ids.insert($0.id).inserted }
    }

    func mappedSubmittedBeacon(radio: APRSStationHistory, filter: APRSMapFilter, at date: Date) -> APRSSubmittedBeacon? {
        guard enabled, let beacon = lastSubmittedBeacon else { return nil }
        let latest = [radio.stations[beacon.source]?.positionAt, history.stations[beacon.source]?.positionAt].compactMap { $0 }.max()
        return filter.submittedBeacon(beacon, latestReceivedAt: latest, at: date)
    }

    private func scheduleCapture() {
        guard enabled, refresh == nil else { return }
        let token = generation
        // The service publishes before mutation. Read completed values on a
        // later main-actor turn, coalescing bursts into one bounded snapshot.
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
            status = "iPhone APRS-IS connected · \(history.stations.count) retained Internet stations"
        } else if service.client.running {
            status = "iPhone APRS-IS connecting / recovering · showing saved Internet positions"
        } else if history.stations.isEmpty {
            status = "iPhone APRS-IS disconnected · open Manage APRS-IS to connect"
        } else {
            status = "iPhone APRS-IS disconnected · showing saved Internet positions"
        }
    }
}
