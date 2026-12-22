import Foundation

enum APRSTripChoice: String, CaseIterable {
    case automatic, bbLink, radtel
    static let key = "aprsCarPlaySource"
    var label: String {
        switch self {
        case .automatic: "Automatic"
        case .bbLink: "Kenwood · B.B. Link"
        case .radtel: "Radtel"
        }
    }

    static func saved(in defaults: UserDefaults) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .automatic
    }
}

/// The preview and dashboard can only read a snapshot of an existing session.
/// Never claim an endpoint, request radio settings or change the phone's APRS route.
struct APRSTripRadio {
    struct Session {
        let id: UUID
        let input: APRSReceiveSource
        let startedAt: Date
        let packets: Int
        let history: APRSStationHistory
        let favorites: Set<String>
    }

    let title: String
    let detail: String
    var session: Session?
    var connectionID: UUID? { session?.id }

    func trip(options: APRSTripOptions, now: Date, fix: APRSTrip.Fix? = nil) -> APRSTrip? {
        guard let session else { return nil }
        return APRSTrip(history: session.history, input: session.input, startedAt: session.startedAt,
                        favorites: session.favorites, options: options, now: now, fix: fix)
    }

    @MainActor static func selected(_ choice: APRSTripChoice, manager: RadtelAPRSManager,
                                    link: BBLinkAPRSSession, defaults: UserDefaults) -> Self {
        let radtel = manager.tripReceiver(defaults: defaults)?.tripRadio
        let kenwood = link.tripRadio
        switch choice {
        case .bbLink: return kenwood
        case .radtel: return radtel ?? Self(title: "Radtel offline", detail: "Start Bluetooth KISS on iPhone while parked.")
        case .automatic:
            if let radtel, radtel.session != nil,
               kenwood.session == nil || defaults.string(forKey: "remoteAPRSSource") == "radtel" { return radtel }
            if kenwood.session != nil || link.running || link.reconnecting || link.stopping { return kenwood }
            return radtel ?? Self(title: "APRS offline", detail: "Connect B.B. Link or Radtel on iPhone while parked.")
        }
    }
}

@MainActor extension BBLinkAPRSSession {
    var tripRadio: APRSTripRadio {
        let title = APRSTripChoice.bbLink.label
        func idle(_ detail: String) -> APRSTripRadio { .init(title: title, detail: detail) }
        if reconnecting { return idle("Reconnecting B.B. Link…") }
        if stopping { return idle("Disconnecting…") }
        guard running, usesAdapterStatus else { return idle("Connect B.B. Link on iPhone while parked.") }
        guard adapterConnected else { return idle("Connecting to B.B. Link…") }
        if configuringRadio { return idle("Packet setup · Reception paused") }
        if checkingRadio { return idle("Adapter connected · Checking Kenwood…") }
        guard radioConnected, let physicalRadioID, let startedAt else {
            return idle("Adapter connected · Kenwood offline")
        }
        var detail = "Adapter and radio connected"
        if let settings = packetSettings, settings.valid {
            let band = settings.band == 0 ? "A" : "B"
            let frequency = PacketRadioSettings.mhz(settings.selected.frequency)
            detail = "Last read · \(band) · \(frequency) MHz · \(settings.bitsPerSecond) bps"
        }
        return .init(title: title, detail: detail, session: .init(id: activitySessionID,
                     input: .init(kind: .bbLink, radioID: physicalRadioID), startedAt: startedAt,
                     packets: sessionPacketCount, history: history, favorites: favorites))
    }
}

@MainActor extension RadtelAPRS {
    var tripRadio: APRSTripRadio {
        let title = radio?.name ?? "Radtel"
        guard connected, usesBluetooth, let connectionID, let startedAt = tools.startedAt else {
            return .init(title: title, detail: phase.rawValue)
        }
        return .init(title: title, detail: "Bluetooth KISS", session: .init(id: connectionID,
                     input: .init(kind: .radtelBluetooth, radioID: radioID), startedAt: startedAt,
                     packets: packetCount, history: tools.history, favorites: tools.favorites))
    }
}

@MainActor extension RadtelAPRSManager {
    func tripReceiver(defaults: UserDefaults) -> RadtelAPRS? {
        let active = activeReceivers.filter(\.usesBluetooth)
        if active.count == 1 { return active.first }
        guard let id = UUID(uuidString: defaults.string(forKey: "radtelAPRSRadioID") ?? "") else { return nil }
        return active.first { $0.radioID == id }
    }
}
