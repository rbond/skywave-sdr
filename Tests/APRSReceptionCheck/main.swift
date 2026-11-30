import Foundation

@main struct APRSReceptionChecks {
    static func main() throws {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func packet(_ path: String = "", body: String = ">Position unchanged", source: String = "N0PEER", destination: String = "APRS", delta: Double = 0) -> APRSPacket {
            APRSPacket(tnc2: "\(source)>\(destination)\(path.isEmpty ? "" : "," + path):\(body)", time: now.addingTimeInterval(delta))!
        }
        func inspect(_ path: String) -> APRSRouteInspection { .init(APRSReceptionHeader(packet: packet(path)).outer) }
        check(inspect("").kind == .likelyDirect && inspect("").used.isEmpty, "An empty path is only likely direct, not verified RF reach")
        let requested = inspect("WIDE1-1,WIDE2-1")
        check(requested.kind == .likelyDirect && requested.used.isEmpty && requested.steps.allSatisfy { $0.alias && $0.use == .unused }, "Requested aliases do not count as used hops")
        check(inspect("WIDE2-1").used.isEmpty, "Do not infer a hop by subtracting numbers in a configured alias")
        let single = inspect("N0DIGI*,WIDE2-1")
        check(single.kind == .relayed && single.used.count == 1 && single.lastUsed?.address == "N0DIGI", "A used callsign is distinguished from an unused request")
        let implicit = inspect("N0DIG1,N0DIG2*,WIDE2-1")
        check(implicit.steps.map(\.use) == [.inferred, .marked, .unused], "Last-star TNC2 notation preserves the implicit used prefix")
        check(inspect("N0DIG1*,N0DIG2*,WIDE2-1").used.count == 2, "Multiple AX.25 H-bit stars are accepted")
        check(inspect("WIDE1-1*").lastUsed?.alias == true, "A used alias does not become an identified physical repeater")
        check(inspect("RFONLY,NOGATE").used.isEmpty && inspect("RFONLY,NOGATE").kind == .likelyDirect, "Gating hints are not Internet markers or used repeaters")
        for q in APRSRouteInspection.qConstructs {
            let route = inspect("N0DIGI*,\(q),IGATE*")
            check(route.kind == .network && route.used.count == 1 && route.lastUsed?.address == "N0DIGI", "\(q) and following gateway metadata add no RF hops")
        }
        check(inspect("qar,IGATE").kind == .unknown, "Unrecognized lowercase tokens cannot establish direct reception")
        check(inspect("QAR,IGATE").kind == .unknown, "Case-changed q-like tokens are ambiguous rather than evidence of direct RF")
        check(inspect("TCPIP*,IGATE*").used.isEmpty && inspect("TCPIP*,IGATE*").kind == .network, "TCPIP and gateway stars are not RF digipeaters")
        check(inspect("TCPXX*,IGATE").kind == .network, "Legacy Internet metadata is recognized")
        check(APRSRouteInspection(APRSReceptionHeader(packet: packet(body: ">TCPIP and qAR are text here")).outer).kind == .likelyDirect, "Payload text does not become routing metadata")
        for invalid in ["N0BAD-16", "DIGI**", "lowercase", "BAD!", "-1", "DIGI-", "DIGI-999"] {
            check(inspect(invalid).kind == .unknown, "Malformed \(invalid) must not be called direct")
        }
        let nineRF = Array(repeating: "N0DIGI", count: 9).joined(separator: ",")
        check(inspect(nineRF).kind == .unknown, "Too many ordinary RF path entries cannot establish a direct route")
        let longNetwork = packet(Array(repeating: "N0DIGI*", count: 8).joined(separator: ",") + ",qAR,IGATE")
        check(APRSReceptionHeader(packet: longNetwork).valid && APRSRouteInspection(APRSReceptionHeader(packet: longNetwork).outer).kind == .network,
            "TNC2 Internet metadata can extend the eight RF address slots")

        let third = packet("N0DIGI*", body: "}N0ORIG>APRS,TCPIP,IGATE*:>Relayed payload", source: "IGATE")
        let header = APRSReceptionHeader(packet: third)
        check(header.thirdParty && header.embedded?.source == "N0ORIG" && header.outer.source == "IGATE", "Outer source and third-party origin stay separate")
        check(APRSReceptionRecord(packet: third, recent: []).title == "Third-party packet", "Third-party traffic is not presented as direct from the original station")
        check(APRSRouteInspection(header.embedded!).used.isEmpty, "Embedded gateway metadata does not fabricate RF hops")
        let malformed = APRSReceptionHeader(packet: packet(body: "}not a header"))
        check(malformed.thirdParty && malformed.embedded == nil, "Malformed encapsulation remains explicit and unclassified")
        let combining = APRSReceptionHeader(packet: packet(body: "}\u{0301}broken"))
        check(combining.thirdParty && combining.embedded == nil, "The ASCII data-type byte is recognized even before malformed combining text")
        let nested = APRSReceptionHeader(packet: packet(body: "}N0MID>APRS:}N0DEEP>APRS:>hello"))
        check(nested.embedded?.source == "N0MID" && nested.nestedThirdParty, "Nested encapsulation is bounded to one header layer")
        let emptyToken = APRSReceptionHeader(packet: packet(body: "}N0ORIG>APRS,,DIGI*:>hello"))
        check(emptyToken.embedded == nil, "Empty embedded path slots are not silently repaired")
        let decoded = try JSONDecoder().decode(APRSReceptionHeader.self, from: JSONEncoder().encode(header))
        check(decoded == header, "Bounded header facts round-trip for Through Mac")

        let anchor = packet()
        let repeated = packet("N0DIGI*", delta: 5)
        let justInside = packet("N0DIG2*", delta: 30)
        let outside = packet("N0DIG3*", delta: 30.001)
        let changed = packet(body: ">Different payload", delta: 2)
        let otherOrigin = packet(source: "N0OTHER", delta: 2)
        let otherDestination = packet(destination: "APZ001", delta: 2)
        let record = APRSReceptionRecord(packet: anchor, recent: [anchor, repeated, repeated, justInside, outside, changed, otherOrigin, otherDestination])
        check(record.matchingCopies == 3 && record.variants.count == 3, "Matching copies use exact identity/payload, a bounded window and unique record IDs")
        check(record.variants.contains { $0.path.isEmpty && $0.copies == 1 }, "The direct-looking copy stays separate from relayed variants")
        let missing = APRSReceptionRecord(packet: anchor, recent: [repeated])
        check(missing.matchingCopies == 2, "An archived station's selected packet remains an observation even if outside the recent cache")
        let identicalRetry = packet(delta: 10)
        check(APRSReceptionRecord(packet: anchor, recent: [anchor, identicalRetry]).matchingCopies == 2, "Identical later transmissions are counted as matching records, not proven duplicates")
        let nfc = packet(body: ">caf\u{00e9}"), nfd = packet(body: ">cafe\u{0301}", delta: 1)
        check(APRSReceptionRecord(packet: nfc, recent: [nfc, nfd]).matchingCopies == 1, "Stored payload comparison does not normalize different UTF-8 text")
        let many = (0..<12).map { packet("N0D\($0)*", delta: Double($0)) }
        let capped = APRSReceptionRecord(packet: anchor, recent: many)
        check(capped.matchingCopies == 13 && capped.variants.count == 8 && capped.omittedVariants == 5, "The inspector caps path variants while preserving observed totals")
        let frozen = APRSReceptionRecord(packet: anchor, recent: [anchor])
        check(frozen.matchingCopies == 1 && frozen.header.outer.path.isEmpty, "An inspection freezes the selected packet instead of following the latest station path")
        check(APRSReceptionRecord(packet: repeated, recent: [repeated], isSample: true).title == "Sample packet", "Preview traffic is never represented as actual RF reception")
        let remote = APRSReceptionRecord(header: header, recordedAt: now)
        check(remote.matchingCopies == nil && remote.variants.isEmpty, "Through Mac does not invent matching-copy statistics from abbreviated payloads")
        let oversized = APRSRouteHeader(source: "N0TEST", destination: "APRS", path: Array(repeating: "N0DIGI", count: 17))
        check(!oversized.valid && APRSRouteInspection(oversized).kind == .unknown, "Header limits fail conservatively")

        let outbound = try APRSOutboundPacket.beacon(from: "N0PEER", path: "WIDE1-1,WIDE2-1", latitude: 40, longitude: -75, symbol: "[", comment: "")
        var bytes = outbound.ax25; bytes[20] |= 0x80
        let ax25 = APRSPacket(ax25: bytes, time: now)!
        check(ax25.path == ["WIDE1-1*", "WIDE2-1"] && APRSRouteInspection(APRSReceptionHeader(packet: ax25).outer).kind == .relayed,
            "The actual AX.25 decoder's repeated bit drives inspection without changing the packet")
        check(outbound.ax25[20] & 0x80 == 0, "Reception inspection never changes an outbound path")
        print("PASS: \(checks) reception assertions; AX.25/TNC2 markings, aliases, q/gateway metadata, encapsulation, bounded matching copies and conservative inference. No radio or RF.")
    }
}
