import Foundation

private let receivedBody = #"`p<jl"xK\>"7n} Mobile^"# + "\r"
private let receivedLine = "KM4YSC-2>S3UW6U,WIDE1-1,WIDE2-1:" + receivedBody
private let expected = APRSPosition(latitude: 33 + 57.65 / 60, longitude: -(84 + 32.78 / 60))
private let date = Date(timeIntervalSince1970: 1_000)

private func frame(destination: String = "S3UW6U", body: String = receivedBody) -> [UInt8] {
    func address(_ name: String, flags: UInt8) -> [UInt8] {
        name.padding(toLength: 6, withPad: " ", startingAt: 0).utf8.map { $0 << 1 } + [flags]
    }
    return address(destination, flags: 0x60) + address("KM4YSC", flags: 0x65) + [3, 0xf0] + Array(body.utf8)
}

private final class ReceivedPackets: @unchecked Sendable {
    private let lock = NSLock()
    private var packets: [APRSPacket] = []
    func append(_ packet: APRSPacket) { lock.withLock { packets.append(packet) } }
    var values: [APRSPacket] { lock.withLock { packets } }
}

@main struct APRSPositionChecks {
    static func main() throws {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            checks += 1; precondition(condition(), message)
        }
        func near(_ actual: APRSPosition?, _ wanted: APRSPosition = expected) -> Bool {
            guard let actual else { return false }
            return abs(actual.latitude - wanted.latitude) < 1e-9 && abs(actual.longitude - wanted.longitude) < 1e-9
        }
        func packet(_ destination: String, _ body: String = receivedBody) -> APRSPacket {
            APRSPacket(tnc2: "N0TEST>\(destination):\(body)", time: date)!
        }
        let received = APRSPacket(tnc2: receivedLine, time: date)!
        check(near(received.position) && received.body == receivedBody && received.destination == "S3UW6U",
              "Actual KM4YSC-2 payload decodes without changing the received bytes")
        check(near(APRSPacket(ax25: frame(), time: date)?.position), "Native AX.25 has the same Mic-E coordinates")
        for type: UInt8 in [28, 29, 39, 96] {
            let body = String(decoding: [type] + receivedBody.utf8.dropFirst(), as: UTF8.self)
            check(near(packet("S3UW6U", body).position), "Current, old and beta Mic-E identifiers")
        }
        check(near(packet("S3UW6U-15").position), "Destination SSID is a path code, not latitude")
        check(near(packet("D3FW6U").position), "Custom-message latitude digits")
        check(near(packet("335765").position, .init(latitude: -expected.latitude, longitude: -expected.longitude)), "Southern/eastern hemispheres")

        // Independent APRS101 chapter 10 example: longitude 112 degrees 7.74 W.
        let official = #"`(_fn"Oj/"#
        check(near(packet("T4SQW4", official).position, .init(latitude: 44 + 31.74 / 60, longitude: 112 + 7.74 / 60)),
              "Northern/eastern official example with +100 longitude offset")
        for (destination, latMinutes, lonMinutes) in [
            ("T4SQWZ", 31.75, 7.75), ("T4SQZZ", 31.5, 7.5),
            ("T4SZZZ", 35.0, 5.0), ("T4ZZZZ", 30.0, 30.0)
        ] {
            check(near(packet(destination, official).position, .init(latitude: 44 + latMinutes / 60, longitude: -(112 + lonMinutes / 60))),
                  "All four ambiguity levels centre both coordinates")
        }
        check(near(packet("33LLLL").position, .init(latitude: -33.5, longitude: 84.5)), "Southern/eastern L ambiguity")
        check(near(packet("33KLLL").position, .init(latitude: -33.5, longitude: 84.5)), "Custom K ambiguity")
        for (degreeByte, offset, degrees) in [(UInt8(118), "P", 0.0), (127, "P", 9.0), (108, "P", 100.0), (117, "P", 109.0)] {
            var bytes = Array(receivedBody.utf8); bytes[1] = degreeByte
            let destination = "S3UW" + offset + "U"
            check(near(packet(destination, String(decoding: bytes, as: UTF8.self)).position,
                       .init(latitude: 33 + 57.05 / 60, longitude: -(degrees + 32.78 / 60))), "Longitude 0–9 and 100–109 transformations")
        }
        var control = Array(receivedBody.utf8); control[3] = 28; control[4] = 28; control[5] = 28; control[6] = 28
        check(near(packet("S3UW6U", String(decoding: control, as: UTF8.self)).position,
                   .init(latitude: expected.latitude, longitude: -(84 + 32.0 / 60))), "Nonprinting ASCII is preserved")
        for destination in ["APRS", "S3UW6", "S3UW6UU", "S3UW6U-16", "S3UW6U-", "S3UW6U-1-2", "S3UA6U", "S3UM6U", "S3UZ6U", "ZZZZZZ", "Y9UW6U", "S3VW6U", "é3UW6U"] {
            check(packet(destination).position == nil, "Reject malformed/out-of-range Mic-E destination \(destination)")
        }
        for length in 1..<9 { check(packet("S3UW6U", String(receivedBody.prefix(length))).position == nil, "Truncated mandatory fields") }
        for (index, bad): (Int, UInt8) in [(0, 33), (1, 37), (2, 98), (3, 128), (4, 0), (5, 0), (6, 0), (7, 32), (8, 33)] {
            var bytes = Array(receivedBody.utf8); bytes[index] = bad
            check(packet("S3UW6U", String(decoding: bytes, as: UTF8.self)).position == nil, "Malformed mandatory field \(index)")
        }

        for source in [APRSInputSource.kiss, .radtel, .kenwood] {
            let bytes = source == .kenwood ? Array((receivedLine + "\n").utf8) : KISSFrame.data(frame())
            for split in 0...bytes.count {
                var input = APRSPacketInput(source: source)
                let packets = input.append(Array(bytes.prefix(split)), at: date) + input.append(Array(bytes.dropFirst(split)), at: date)
                check(packets.count == 1 && near(packets[0].position), "KISS/Radtel/text incremental split \(split)")
            }
        }
        let output = ReceivedPackets()
        let decoder = APRSDecoder { output.append($0) }
        let audio = packetAudio(frame())
        for start in stride(from: 0, to: audio.count, by: 512) {
            decoder.append(Array(audio[start..<min(start + 512, audio.count)]), endingAt: date)
        }
        check(output.values.count == 1 && near(output.values.first?.position), "Bell 202 audio/HDLC/CRC reaches shared Mic-E parser")

        let weather = packet("APRS", "!4903.50N/07201.75W_220/004g005t068h45")
        check(near(weather.position, .init(latitude: 49 + 3.5 / 60, longitude: -(72 + 1.75 / 60))) && weather.weather?.temperatureF == 68,
              "Existing uncompressed/weather positions")
        check(near(packet("APRS", "!/5L!!<*e7>7P[").position,
                   .init(latitude: 90 - 15_427_503.0 / 380_926, longitude: -180 + 20_427_156.0 / 190_463)), "Existing base91 compression")
        let object = packet("APRS", ";TESTOBJ  *191200z3400.00N/08400.00WrTest")
        check(object.object == "TESTOBJ" && near(object.position, .init(latitude: 34, longitude: -84)), "Existing object positions")
        try checkArchives(received, check: { check($0, $1) }, near: near)
        print("PASS: \(checks) Mic-E position, framing, AFSK, archive migration and existing-format checks")
    }

    private static func checkArchives(_ received: APRSPacket, check: (Bool, String) -> Void,
                                      near: (APRSPosition?, APRSPosition) -> Bool) throws {
        var history = APRSStationHistory()
        history.receive(received)
        let newer = APRSPacket(tnc2: receivedLine, time: date.addingTimeInterval(10))!
        history.receive(newer)
        let status = APRSPacket(tnc2: "KM4YSC-2>APRS:>Later status", time: date.addingTimeInterval(20))!
        history.receive(status)
        // Simulate version-1 archives written before Mic-E support.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(history)) as! [String: Any]
        var recent = json["recent"] as! [[String: Any]]
        for index in recent.indices { recent[index].removeValue(forKey: "position") }
        json["recent"] = recent
        var stations = json["stations"] as! [String: [String: Any]]
        stations["KM4YSC-2"]?.removeValue(forKey: "position"); stations["KM4YSC-2"]?["trail"] = []
        json["stations"] = stations
        let restored = try JSONDecoder().decode(APRSStationHistory.self, from: JSONSerialization.data(withJSONObject: json))
        check(near(restored.stations["KM4YSC-2"]?.position, expected) && restored.stations["KM4YSC-2"]?.trail.count == 2, "Old archive repairs station position/trail behind a later status")
        check(restored.stations["KM4YSC-2"]?.positionAt == newer.time && restored.stations["KM4YSC-2"]?.packet.id == status.id,
              "Repaired position age retains actual reception time and latest status")
        check(restored.recent.map(\.id) == history.recent.map(\.id) && near(restored.recent[1].position, expected), "Archive packets regain positions while preserving IDs/order")
        let twice = try JSONDecoder().decode(APRSStationHistory.self, from: JSONEncoder().encode(restored))
        check(twice.stations["KM4YSC-2"]?.trail == restored.stations["KM4YSC-2"]?.trail, "Migration is idempotent")
        // Last-heard station can outlive the bounded recent-packet list.
        var stationJSON = stations["KM4YSC-2"]!
        var oldPacket = try JSONSerialization.jsonObject(with: JSONEncoder().encode(received)) as! [String: Any]
        oldPacket.removeValue(forKey: "position"); stationJSON["packet"] = oldPacket
        json["stations"] = ["KM4YSC-2": stationJSON]; json["recent"] = []
        let evicted = try JSONDecoder().decode(APRSStationHistory.self, from: JSONSerialization.data(withJSONObject: json))
        check(near(evicted.stations["KM4YSC-2"]?.position, expected) && evicted.stations["KM4YSC-2"]?.positionAt == received.time, "Recover station-only Mic-E after recent eviction")
        json["stations"] = [:]; json["recent"] = recent
        let removed = try JSONDecoder().decode(APRSStationHistory.self, from: JSONSerialization.data(withJSONObject: json))
        check(removed.stations.isEmpty, "Historical packets never resurrect missing stations")
        let normal = APRSPacket(tnc2: "KM4YSC-2>APRS:!3400.00N/08500.00W>", time: date.addingTimeInterval(30))!
        var mixed = restored; mixed.receive(normal)
        let decoded = try JSONDecoder().decode(APRSStationHistory.self, from: JSONEncoder().encode(mixed))
        check(decoded.stations["KM4YSC-2"]?.position == normal.position, "Older Mic-E cannot replace a newer ordinary position")
        var stale = APRSStationHistory()
        let old = APRSPacket(tnc2: "KM4YSC-2>APRS:!3400.00N/08500.00W>", time: date.addingTimeInterval(-30))!
        stale.receive(old); stale.receive(received)
        var staleJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(stale)) as! [String: Any]
        var staleStations = staleJSON["stations"] as! [String: [String: Any]]
        staleStations["KM4YSC-2"]?["packet"] = oldPacket
        staleStations["KM4YSC-2"]?["position"] = ["latitude": 34.0, "longitude": -85.0]
        staleStations["KM4YSC-2"]?["trail"] = [["position": ["latitude": 34.0, "longitude": -85.0], "time": old.time.timeIntervalSinceReferenceDate]]
        staleJSON["stations"] = staleStations; staleJSON["recent"] = [oldPacket]
        let repaired = try JSONDecoder().decode(APRSStationHistory.self, from: JSONSerialization.data(withJSONObject: staleJSON))
        check(near(repaired.stations["KM4YSC-2"]?.position, expected) && repaired.stations["KM4YSC-2"]?.trail.count == 2,
              "Recovered Mic-E replaces a stale ordinary cached position without losing its trail")
    }
}

/// Independent NRZI/HDLC fixture with real bit stuffing and AX.25 FCS.
private func packetAudio(_ frame: [UInt8]) -> [Float] {
    var bytes = frame, crc: UInt16 = 0xffff
    for byte in bytes {
        crc ^= UInt16(byte)
        for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0x8408) }
    }
    crc ^= 0xffff; bytes += [UInt8(truncatingIfNeeded: crc), UInt8(crc >> 8)]
    let flag = [false, true, true, true, true, true, true, false]
    var bits = Array(repeating: flag, count: 12).flatMap { $0 }, ones = 0
    for byte in bytes { for bit in 0..<8 {
        let one = byte & (1 << bit) != 0; bits.append(one); ones = one ? ones + 1 : 0
        if ones == 5 { bits.append(false); ones = 0 }
    } }
    bits += flag + flag
    var phase = 0.0, mark = false
    return bits.flatMap { bit -> [Float] in
        if !bit { mark.toggle() }
        let step = 2 * Double.pi * (mark ? 1200 : 2200) / 48_000
        return (0..<40).flatMap { _ -> [Float] in phase += step; let value = Float(sin(phase)) * 0.5; return [value, value] }
    }
}
