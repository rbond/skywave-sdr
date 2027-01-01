import SwiftUI
@testable import SkywaveSDR

@MainActor func checkPhoneMedia() async throws {
    // RemoteClient is the offline host's stand-in. No live connection, audio,
    // credentials, artwork URLs or recognition service are needed to render.
    let client = RemoteClient()
    let controls = RemoteSignalControls(receiverID: "sdr:fixture", mode: "Broadcast FM", frequency: 94_900_000,
        settings: ReceiverSignalSettings(), channelBandwidth: 190_000, channelMinimum: 120_000,
        channelMaximum: 240_000, channelDefault: 200_000, hardwareBandwidths: ReceiverHardwareFilters.rspBandwidths,
        hardwareBandwidthSupported: true, sdrplay: true, highZ: false, voice: false, blankerSupported: true,
        gain: RemoteReceiverGain(settings: ReceiverGainSettings(rspLNA: 3, rspAutomaticIF: false),
                                 maximumLNA: 8, rtlTunerGains: [], overload: false),
        squelch: ReceiverSquelchSettings(mode: .adaptive))
    let radio = RemoteRadioStatus(receiver: "SDRplay RSP2pro", detail: "Receiving", running: true,
        receiving: true, canControl: true, frequency: controls.frequency, mode: controls.mode,
        minimumFrequency: 1_000, maximumFrequency: 2_000_000_000, step: 100_000, modes: [controls.mode],
        profile: "Simulated", pinCount: 0, pins: [], selectedReceiverID: controls.receiverID, signalControls: controls)
    client.radio = radio
    precondition(controls.valid)
    try await checkPhoneSpectrum(radio)
    try await capturePhone(ScrollView {
        RemoteSignalControlsView(client: client, controls: controls).padding(12)
    }, "signal-controls", height: 1_520)
    precondition(client.radio?.signalControls == controls)

    let request = UUID()
    let source = SongSourceContext(receiverID: controls.receiverID, receiverName: radio.receiver,
                                   frequency: radio.frequency, mode: radio.mode)
    let result = SongIdentificationResult(requestID: request, source: source,
        match: SongMatch(title: "Summer Skies", artist: "The Sample Band"),
        matchedAt: Date(timeIntervalSince1970: 1_800_000_000))
    let song = RemoteSongIdentificationState(id: request, receiverID: source.receiverID, phase: .matched, result: result)
    precondition(song.valid)
    client.songIdentification = song
    try await capturePhone(RemoteSongIdentificationView(client: client), "song-matched", height: 422)
    precondition(client.songIdentification == song)
    try await checkPhoneDigital()
}

@MainActor private func checkPhoneSpectrum(_ radio: RemoteRadioStatus) async throws {
    let model = RemoteSpectrumModel()
    // 32 seconds of deterministic, quantized data across a 10 MHz passband.
    for row in 0..<160 {
        var levels = Data()
        for bin in 0..<512 {
            var level = 57 + (bin * bin + 11 * row + 13 * bin * row) % 27
            for peak in [41, 92, 134, 203, 256, 327, 398, 460, 501] {
                let distance = abs(bin - peak)
                if distance < 9 { level += max(0, 138 - peak % 50 - distance * 15) }
            }
            levels.append(UInt8(level))
        }
        model.accept(RemoteSpectrumFrame(frequency: radio.frequency, mode: radio.mode, sequence: row,
            lowerHz: 89_900_000, upperHz: 99_900_000, levels: levels))
    }
    let image = model.waterfall
    precondition(image?.width == 512 && image?.height == 160)
    try await capturePhone(RemoteSpectrumDisplay(model: model, radio: radio, listening: true,
        setListening: { _ in preconditionFailure("Unexpected listening change") },
        tune: { _, _ in preconditionFailure("Unexpected retune") }), "spectrum")
    precondition(model.frame?.sequence == 159 && model.frame?.frequency(at: 0.5) == radio.frequency)
    precondition(model.waterfall === image)
}

@MainActor private func checkPhoneDigital() async throws {
    let model = RemoteDigitalModel(), run = UUID()
    let time = Date(timeIntervalSince1970: 1_800_000_000)
    let stations = [("K1ABC", "FN31", 41.5, -73.0), ("G4XYZ", "IO91", 51.5, -1.0), ("JA1XYZ", "PM95", 35.5, 139.0)]
    let decoded = stations.enumerated().map { i, sample in
        RemoteDigitalDecode(id: "station-\(i)", time: time, mode: "FT8", frequency: 14_074_000,
            snr: -14 + i * 3, audioOffset: 850 + i * 600, timingOffset: 0.2, message: "CQ \(sample.0) \(sample.1)",
            station: sample.0, grid: sample.1, latitude: sample.2, longitude: sample.3)
    }
    let state = RemoteDigitalState(sessionID: run, running: true, receiving: true, decoding: false, canControl: true,
        mode: "FT8", frequency: 14_074_000, receiverID: "rsp", receiver: "SDRplay RSP2pro",
        detail: "3 decoded in the last 15-second slot.", availableModes: [.ft8, .ft4, .wspr],
        receivers: [.init(id: "rsp", name: "SDRplay RSP2pro", available: false, detail: "Digital Modes",
                          minimum: 1_000, maximum: 2_000_000_000)], decodes: decoded)
    precondition(state.valid)
    model.accept(state)
    for row in 0..<150 {
        let levels = Data((0..<321).map { bin -> UInt8 in
            let active = row % 75 < 65 && (85...209).contains(bin) && (bin - 85) % 60 < 5
            return UInt8((active ? 156 : 62) + (bin * 7 + bin * row + row) % 25)
        })
        model.signal.accept(RemoteDigitalSpectrum(sessionID: run, end: time.addingTimeInterval(Double(row) * 0.2),
            levels: levels, waterfall: Data(levels.map { $0 > 100 ? $0 + 48 : $0 - 55 })))
    }
    let image = model.signal.waterfall
    precondition(image?.width == 321 && image?.height == 300)
    let content = RemoteDigitalContent(model: model,
        start: { _, _, _ in preconditionFailure("Unexpected decoder start") },
        stop: { preconditionFailure("Unexpected decoder stop") })
    try await capturePhone(content, "digital", height: 1_550)
    // This host runs with a fresh, disposable Application Support directory.
    let planner = SatellitePlannerStore.shared
    precondition(planner.library.observer == nil)
    try planner.setObserver(SatelliteObserver.maidenhead("IO91")!)
    try await capturePhone(content, "digital-path", liveOnly: true)
    precondition(planner.library.observer?.gridSquare != nil)
    precondition(model.state == state && model.signal.frame?.sessionID == run && model.signal.waterfall === image)
}
