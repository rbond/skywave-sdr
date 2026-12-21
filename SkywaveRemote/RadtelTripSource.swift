import Foundation

@MainActor extension RadtelAPRS {
    func trip(options: RadtelTripOptions, now: Date, fix: RadtelTrip.Fix? = nil) -> RadtelTrip? {
        guard connected, usesBluetooth, let startedAt = tools.startedAt else { return nil }
        return RadtelTrip(history: tools.history, radioID: radioID, startedAt: startedAt,
                          favorites: tools.favorites, options: options, now: now, fix: fix)
    }
}

@MainActor extension RadtelAPRSManager {
    // Inspect existing sessions only. Looking at the dashboard never creates
    // a receiver, claims a Bluetooth endpoint or restores a stopped session.
    func tripReceiver(defaults: UserDefaults) -> RadtelAPRS? {
        let active = activeReceivers.filter(\.usesBluetooth)
        if active.count == 1 { return active.first }
        guard let id = UUID(uuidString: defaults.string(forKey: "radtelAPRSRadioID") ?? "") else { return nil }
        return active.first { $0.radioID == id }
    }
}
