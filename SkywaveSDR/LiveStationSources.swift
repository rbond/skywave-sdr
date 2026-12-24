import Foundation

/// Only read a decoder already running on the chosen physical device. An
/// inactive source produces an empty snapshot that removes prior observations.
enum LiveStationSources {
    @MainActor static func current(_ module: LiveModule, in session: RadioSession, device: RadioDevice) -> [LiveStationItem] {
        let key = device.physicalIdentity
        let now = Date()
        switch module {
        case .aircraft:
            guard session.aircraftReception?.device.physicalIdentity == key else { return [] }
            let sample = session.snapshot(for: .aircraft)
            guard session.isLiveAircraftSnapshot(sample) else { return [] }
            return aircraft(sample.aircraft, now: now)
        case .aprs:
            guard session.receiverActivities.contains(.aprs), session.assignedReceiver(for: .aprs)?.physicalIdentity == key,
                  session.sdrAPRSTools.isReceiving, let start = session.sdrAPRSTools.startedAt else { return [] }
            let sample = session.snapshot(for: .aprs)
            guard sample.receiving, !sample.replaying, sample.tunedFrequency == APRSDecoder.frequency else { return [] }
            return aprs(session.sdrAPRSTools.history.recent, since: start, now: now)
        case .digital:
            if session.receiverActivities.contains(.wspr), session.assignedReceiver(for: .wspr)?.physicalIdentity == key {
                let sample = session.snapshot(for: .wspr)
                guard sample.receiving, !sample.replaying else { return [] }
                return digital(session.liveWSPRDecodes, now: now)
            }
            let digitalSession = session.digitalReception
            guard digitalSession.running, session.ftReceptionPhase == .receiving,
                  digitalSession.receiver?.physicalIdentity == key else { return [] }
            let sample = session.snapshot(for: .ftDigital)
            guard sample.receiving, !sample.replaying else { return [] }
            return digital(digitalSession.messages, now: now)
        case .calendar, .discoveries: return []
        }
    }

    static func aircraft(_ tracks: [AircraftTrack], now: Date) -> [LiveStationItem] {
        var seen = Set<UInt32>()
        return tracks.prefix(500).compactMap { track in
            guard (-1...60).contains(now.timeIntervalSince(track.lastSeen)), track.id <= 0xffffff,
                  seen.insert(track.id).inserted else { return nil }
            var item = LiveStationItem(timestampMs: LiveStationItem.time(track.lastSeen), id: track.address,
                                        callsign: LiveStationItem.call(track.callsign))
            if let fix = track.position, (-1...45).contains(now.timeIntervalSince(fix.receivedAt)),
               (-90...90).contains(fix.latitude), (-180...180).contains(fix.longitude) {
                item.lat = fix.latitude
                item.lon = fix.longitude
            }
            item.altitudeFt = track.altitudeFeet.flatMap { (-2000...150000).contains($0) ? $0 : nil }
            item.verticalFpm = track.verticalRateFeetPerMinute.flatMap { (-100000...100000).contains($0) ? $0 : nil }
            item.speedKt = track.groundSpeedKnots.flatMap { (0...5000).contains($0) ? $0 : nil }
            item.trackDeg = track.trueTrackDegrees.flatMap { (0...360).contains($0) ? $0 : nil }
            return item
        }
    }

    static func aprs(_ recent: [APRSPacket], since start: Date, now: Date) -> [LiveStationItem] {
        // Work from original packets, never the combined RF/APRS-IS station
        // cache. Position, weather and telemetry must each have RF provenance.
        var stations: [String: LiveStationItem] = [:]
        for packet in recent.prefix(400) {
            guard packet.receivedVia?.kind == .sdr, packet.time >= start,
                  (-1...86400).contains(now.timeIntervalSince(packet.time)),
                  !packet.body.hasPrefix(":"), !packet.body.hasPrefix("}"),
                  !packet.isObjectRemoval, packet.object == nil,
                  let call = LiveStationItem.call(packet.source) else { continue }
            let telemetry = APRSDataDecoder.reading(packet.body)
            guard packet.position != nil || packet.weather != nil || telemetry != nil else { continue }
            var item = stations[call] ?? LiveStationItem(timestampMs: LiveStationItem.time(packet.time), callsign: call)
            if item.lat == nil, let position = packet.position, position.valid {
                item.lat = position.latitude
                item.lon = position.longitude
                item.symbol = packet.symbol
            }
            if item.weather == nil, let weather = packet.weather {
                let fields = [weather.temperatureF.map { "\($0)°F" }, weather.humidity.map { "\($0)% humidity" },
                              weather.windMPH.map { "Wind \($0) mph" }].compactMap { $0 }
                if !fields.isEmpty { item.weather = fields.joined(separator: " · ") }
            }
            if item.telemetry == nil, let telemetry {
                var fields = telemetry.analog.enumerated().compactMap { index, value in
                    value.map { "A\(index + 1) \($0)" }
                }
                if let bits = telemetry.bits { fields.append("Bits " + bits.map { $0 ? "1" : "0" }.joined()) }
                if !fields.isEmpty { item.telemetry = fields.joined(separator: " · ") }
            }
            stations[call] = item
        }
        return stations.values.sorted { $0.timestampMs > $1.timestampMs }
    }

    static func digital(_ decodes: [FTDecode], now: Date) -> [LiveStationItem] {
        decodes.prefix(500).compactMap { decode in
            guard [.ft8, .ft4, .wspr].contains(decode.mode), decode.frequency > 0,
                  (-1...86400).contains(now.timeIntervalSince(decode.time)),
                  !decode.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  decode.message.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            var item = LiveStationItem(timestampMs: LiveStationItem.time(decode.time),
                                        callsign: LiveStationItem.call(decode.station))
            item.frequency = decode.frequency
            item.mode = decode.mode.rawValue
            item.text = String(decode.message.unicodeScalars.prefix(256))
            item.snr = (-200...200).contains(decode.snr) ? decode.snr : nil
            item.grid = LiveStationItem.locator(decode.locator)
            return item
        }
    }
}

struct LiveCalendarSelection: Sendable {
    let channel: ActivityHistoryChannel
    let publicLabel: String

    @MainActor func read(_ session: RadioSession, now: Date = .now) async throws -> [LiveStationItem] {
        let end = now
        let start = Date(timeIntervalSince1970: floor(end.timeIntervalSince1970 / 3600) * 3600 - 71 * 3600)
        let period = DateInterval(start: start, end: end)
        if channel.source.countsChecks {
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(secondsFromGMT: 0)!
            let windows = try await session.discoveryFleet.notebook.calendarSnapshot()
            let buckets = try await DiscoveryCalendarWindow.buckets(windows, channel: channel, during: period, calendar: utc)
            return buckets.map { point($0.start, $0.checked, $0.detected) }
        }
        let buckets = try await session.channelActivity.read(channel, during: period)
        return buckets.compactMap {
            guard $0.totals.monitored > 0 else { return nil }
            return point($0.start, max(1, Int($0.totals.monitored.rounded())), Int($0.totals.active.rounded()))
        }
    }

    private func point(_ date: Date, _ total: Int, _ active: Int) -> LiveStationItem {
        let stamp = LiveStationItem.time(date)
        var item = LiveStationItem(timestampMs: stamp - stamp % 3_600_000)
        item.frequency = channel.frequency
        item.label = publicLabel
        item.unit = channel.source.countsChecks ? "checks" : "seconds"
        item.checks = total
        item.active = min(total, max(0, active))
        return item
    }
}

struct LiveDiscoverySelection: Sendable {
    // Stable only for this opt-in. Never use a journal UUID on the wire.
    private let publicID = UUID().uuidString
    let entry: SignalDiscovery
    let classification: String
    let clipId, iqId: String?

    func read(_ journal: SignalJournalStore) async throws -> LiveStationItem {
        let media = try await journal.media(entry.id)
        return try project(media.rows)
    }

    func project(_ rows: [[Float]]) throws -> LiveStationItem {
        guard entry.recording == nil, let inspection = WaterfallInspection(entry: entry, rows: rows),
              inspection.waterfall.count >= 8, entry.frequency >= 1, entry.frequency <= Double(UInt32.max),
              entry.frequency >= inspection.waterfall.lower,
              entry.frequency <= inspection.waterfall.lower + inspection.waterfall.span,
              inspection.waterfall.lower >= 0, inspection.waterfall.lower + inspection.waterfall.span <= 4294967296 else {
            throw LiveContributionError.invalid("Select an RF discovery with a complete waterfall and a measured frequency axis.")
        }
        var item = LiveStationItem(timestampMs: LiveStationItem.time(entry.date), id: publicID)
        item.frequency = UInt32(entry.frequency.rounded())
        if let dial = entry.monitorFrequency, dial > 0, dial != item.frequency {
            item.calendarHz = dial
        }
        item.classification = classification
        item.lowerHz = floor(inspection.waterfall.lower)
        item.upperHz = ceil(inspection.waterfall.lower + inspection.waterfall.span)
        // Saved journal rows are newest first. Peak pool wide captures,
        // preserving the measured span and the directions of both axes.
        let width = min(1024, inspection.waterfall.count)
        item.rows = rows.prefix(128).reversed().map { row in
            var bytes = Data(capacity: width)
            for x in 0..<width {
                let range = (x * row.count / width)..<((x + 1) * row.count / width)
                let peak = row[range].max() ?? -128
                bytes.append(UInt8(((min(-0.5, max(-128, peak)) + 128) * 2).rounded()))
            }
            return bytes
        }
        if let ages = inspection.ages, ages.count > 1 {
            let step = ages[1]
            let consistent = ages.prefix(128).enumerated().allSatisfy { abs($1 - Double($0) * step) < 0.001 }
            if consistent, (0.001...86400).contains(step) { item.rowMs = Int((step * 1000).rounded()) }
        }
        item.clipId = clipId
        item.iqId = iqId
        return item
    }
}
