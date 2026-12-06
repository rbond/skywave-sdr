import Foundation

extension SongIdentificationStore {
    func observeDesk(session: RadioSession, receiverID: UInt32?, enabled: Bool) {
        bindSource { [weak session] in
            guard let session else { return SongListeningTarget(unavailableReason: "Open Receiver Desk to identify a song.") }
            guard enabled else {
                return SongListeningTarget(unavailableReason: "Song identification currently supports live SDR broadcast FM, AM and HD Radio.")
            }
            guard let device = session.receiverDevices.first(where: { $0.id == (receiverID ?? session.selectedDevice) }) else {
                return SongListeningTarget(unavailableReason: "Connect an SDR and start live FM, AM or HD Radio in Receiver Desk.")
            }
            guard !session.externalReceiverReservations.contains(where: { $0.device.id == device.id }),
                  !session.receiverActivities.contains(where: { session.assignedReceiver(for: $0)?.id == device.id }) else {
                return SongListeningTarget(unavailableReason: "This receiver is in use by a decoder or scan. Select a live broadcast receiver in Receiver Desk.")
            }
            let radio: any ScanRadio
            if let route = session.deskSession(for: device), !route.closing { radio = route.radio }
            else if session.listeningReceiver?.id == device.id { radio = session.radio }
            else if let route = session.phoneSession(for: device), !route.closing { radio = route.radio }
            else { return SongListeningTarget(unavailableReason: "Start this receiver in broadcast FM, AM or HD Radio.") }
            guard let audio = radio.songAudioState() else {
                return SongListeningTarget(unavailableReason: "Song identification is unavailable on this receiver.")
            }
            let context = SongSourceContext(receiverID: device.physicalIdentity, receiverName: device.name,
                frequency: audio.frequency, mode: audio.mode.rawValue, program: audio.program, tuneEpoch: audio.generation)
            let reason: String?
            if audio.replaying { reason = "Choose Go Live in Receiver Desk to identify the live song." }
            else if !audio.mode.supportsSongIdentification { reason = "Select broadcast FM, AM or HD Radio in Receiver Desk." }
            else if !audio.available { reason = "Start live reception on this receiver, then identify the song." }
            else { reason = nil }
            return SongListeningTarget(radio: radio, source: context, unavailableReason: reason)
        }
    }
}
