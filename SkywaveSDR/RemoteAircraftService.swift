import Foundation

extension RadioSession {
    private var aircraftInput: ReceiverAntenna {
        selectedAntenna == .highZ ? .a : selectedAntenna
    }

    private func aircraftReceiverName(_ device: RadioDevice, antenna: ReceiverAntenna?) -> String {
        // Bound the wire label even for multibyte USB product strings. Use a
        // short opaque suffix to distinguish identical models without serials.
        let label = String(device.name.unicodeScalars.prefix(68))
        let suffix = String(device.discoveryKey.prefix(6)).uppercased()
        let input = device.family == .sdrplay ? " · \((antenna ?? aircraftInput).label)" : ""
        return "\(label) · \(suffix)\(input)"
    }

    private func aircraftChoices() -> [(device: RadioDevice, choice: RemoteAircraftReceiver)] {
        let desk = listeningReceiver?.physicalIdentity
        let current = radio.snapshot()
        let devices = current.devices.sorted { $0.physicalIdentity != desk && $1.physicalIdentity == desk }
        var seen = Set<String>()
        var choices: [(RadioDevice, RemoteAircraftReceiver)] = []
        for device in devices {
            // The Mac's local picker can ask to interrupt playback. A remote
            // start must only use an idle, compatible physical receiver.
            guard !(device.physicalIdentity == desk && current.running),
                  !deskOwnsPlayback(device), deskSession(for: device)?.closing != true,
                  !externalReceiverReservations.contains(where: { $0.device.physicalIdentity == device.physicalIdentity }),
                  !receiverActivities.contains(where: { assignedReceiver(for: $0)?.physicalIdentity == device.physicalIdentity }),
                  registry.blocker(endpointID: device.connectionEndpoint.id,
                    driver: device.family == .sdrplay ? .sdrplay : .rtlSDR, access: .exclusive) == nil,
                  receiverForDigitalReception(.aircraft, frequency: AircraftSignalDecoder.frequency, mode: .adsb,
                    requestedID: device.id, antenna: aircraftInput)?.physicalIdentity == device.physicalIdentity,
                  seen.insert(device.physicalIdentity).inserted else { continue }
            choices.append((device, RemoteAircraftReceiver(id: device.discoveryKey,
                name: aircraftReceiverName(device, antenna: aircraftInput))))
            if choices.count == 40 { break }
        }
        return choices
    }

    func startRemoteAircraft(receiverID: String, owner: UUID) throws {
        guard aircraftReception == nil else { throw RadioError.message("Aircraft tracking is already running.") }
        guard let selected = aircraftChoices().first(where: { $0.choice.id == receiverID }) else {
            throw RadioError.message("That SDR is no longer available. Choose a free 1090 MHz receiver.")
        }
        startAircraftTracking(receiverID: selected.device.id, antenna: aircraftInput, remote: (owner, receiverID))
        guard aircraftReception?.owner == owner else {
            throw RadioError.message("Could not start aircraft tracking. Check the receiver on your Mac.")
        }
    }

    func stopRemoteAircraft(owner: UUID) -> Bool {
        guard aircraftReception?.owner == owner, !aircraftStopping else { return false }
        stopAircraftTracking()
        return true
    }

    /// Neither local flight alerts nor TV reports should treat a frozen
    /// spectrum or a previous tuning as live aircraft.
    func isLiveAircraftSnapshot(_ current: RadioSnapshot) -> Bool {
        guard let run = aircraftReception, !aircraftStopping, !aircraftReceptionFailed,
              let sample = run.sample, sample.time.duration(to: .now) < .seconds(3) else { return false }
        return current.receiving && !current.replaying && current.mode == .adsb
            && current.tunedFrequency == AircraftSignalDecoder.frequency && current.tuneEpoch == sample.epoch
            && (current.deskGainDevice == nil || current.deskGainDevice == run.device.id)
    }

    func remoteAircraftState(for owner: UUID) -> RemoteAircraftState {
        guard let run = aircraftReception else {
            let choices = aircraftChoices().map(\.choice)
            let status: String
            if aircraftReceptionFailed { status = "Tracking failed. Check Live Aircraft Map on your Mac." }
            else if choices.isEmpty { status = "Connect or free a 1090 MHz SDR on your Mac." }
            else { status = "Choose a receiver to start tracking." }
            return RemoteAircraftState(running: false, receiving: false, canStop: false, receiver: "",
                status: status, receivers: choices, messages: 0, tracks: [])
        }

        let receiver = aircraftReceiverName(run.device, antenna: run.antenna)
        let stopping = aircraftStopping || aircraftReceptionFailed
        let canStop = !stopping && run.owner == owner
        let current = snapshot(for: .aircraft)
        guard isLiveAircraftSnapshot(current) else {
            return RemoteAircraftState(running: true, receiving: false, canStop: canStop, receiver: receiver,
                status: stopping ? "Stopping tracking…" : "Waiting for 1090 MHz samples…",
                receivers: [], messages: 0, tracks: [])
        }
        let now = Date()
        let tracks = current.aircraft.compactMap { track -> RemoteAircraftTrack? in
            guard now.timeIntervalSince(track.lastSeen) <= 90 else { return nil }
            let position = track.position.flatMap { fix -> RemoteAircraftPosition? in
                guard now.timeIntervalSince(fix.receivedAt) <= 45 else { return nil }
                return .init(latitude: fix.latitude, longitude: fix.longitude, receivedAt: fix.receivedAt)
            }
            return RemoteAircraftTrack(id: track.id, callsign: track.callsign, lastSeen: track.lastSeen,
                altitudeFeet: track.altitudeFeet, altitudeIsGNSS: track.altitudeIsGNSS,
                groundSpeedKnots: track.groundSpeedKnots, trueTrackDegrees: track.trueTrackDegrees,
                verticalRateFeetPerMinute: track.verticalRateFeetPerMinute,
                verticalRateIsGNSS: track.verticalRateIsGNSS, position: position)
        }
        return RemoteAircraftState(running: true, receiving: true, canStop: canStop, receiver: receiver,
            status: "Listening for ADS-B on 1090 MHz.", receivers: [], messages: current.aircraftMessages, tracks: tracks)
    }
}
