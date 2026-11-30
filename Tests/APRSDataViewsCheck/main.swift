import Foundation

@main struct APRSDataChecks {
    static func main() throws {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(condition(), message) }
        let now = Date(timeIntervalSince1970: 1_000_000)
        func packet(_ body: String, source: String = "N0SENS-7", seconds: Double = 0) -> APRSPacket {
            APRSPacket(tnc2: "\(source)>APRS:\(body)", time: now.addingTimeInterval(seconds))!
        }
        func message(_ address: String, _ text: String) -> String { ":" + address.padding(toLength: 9, withPad: " ", startingAt: 0) + ":" + text }
        let normal = "T#001,000,128,255,999,001,10110000 note,with commas"
        let report = APRSDataDecoder.reading(normal)!
        check(report.sequence == "001" && report.analog == [0,128,255,999,1] && report.bits == [true,false,true,true,false,false,false,false], "Classic/extended values and B1-first bits decode without clamping")
        check(report.comment == " note,with commas", "Telemetry comments retain commas")
        check(APRSDataDecoder.reading("T#MIC001,002,003,004,005,11111111")?.sequence == "MIC", "MIC sequence permits omitted first comma")
        check(APRSDataDecoder.reading("T#MIC,001,002,003,004,005,11111111") != nil, "MIC also permits a comma")
        check(APRSDataDecoder.reading("T#123,12.5,-.5,,+4.25")?.analog == [12.5,-0.5,nil,4.25,nil], "Finite decimal extension and missing channels remain exact")
        check(APRSDataDecoder.reading("T#123,,,,,,01010101")?.analog == [nil,nil,nil,nil,nil], "Digital-only report does not invent analog zeroes")
        check(APRSDataDecoder.reading("T#123,1,2,3,4,5,")?.bits == nil, "Omitted digital channel stays unavailable")
        for bad in ["T#1,1", "T#1234,1", "T#ABC,1", "T#123", "T#123,", "T#123,,,,,,", "T#123,nan", "T#123,inf", "T#123,1e6", "T#123,--1", "T#123,1.2.3", "T#123,1000000000001", "T#123,1,2,3,4,5,101", "T#123,1,2,3,4,5,101x0101", "T#123,1\n", "T#123,📻"] {
            check(APRSDataDecoder.reading(bad) == nil, "Malformed/unsupported numeric report must fail")
        }
        var definition = APRSDataDecoder.Definition()
        func apply(_ text: String, address: String = "N0SENS-7") -> Bool {
            definition.apply(APRSDataDecoder.message(packet(message(address,text)))!, at: now)
        }
        check(apply("PARM.Battery,,Temp,,,,Door"), "Names allow omitted positional fields")
        check(definition.name(0) == "Battery" && definition.name(1) == "A2" && definition.name(6) == "Door", "Names preserve analog/digital positions")
        check(apply("UNIT.V,,,deg.C,,Open"), "Unit/label fields decode")
        check(apply("EQNS.0,.1,0,1,2,3"), "Complete coefficient triplets decode")
        check(definition.equation(0)?.convert(125) == 12.5 && definition.equation(1)?.convert(2) == 11 && definition.equation(2) == nil, "Quadratic scaling uses only heard complete channel coefficients")
        let prior = definition.equation(0)
        check(!apply("EQNS.0,nan,0") && definition.equation(0) == prior, "Invalid definitions do not replace valid heard coefficients")
        check(apply("BITS.01010101,Test project,with comma") && definition.sense == [false,true,false,true,false,true,false,true] && definition.project == "Test project,with comma", "Bit sense and full project title decode")
        check(!apply("BITS.0101010x,wrong"), "Invalid bit sense rejected")
        check(!apply("BITS.01010101wrong"), "Missing project separator rejected")
        check(!apply("PARM.Impostor", address: "N0OTHER"), "Definitions cannot configure a different station")
        check(!apply("PARM.Wrong SSID", address: "N0SENS-9"), "Definitions require exact SSID")
        check(!apply("PARM." + Array(repeating: "x", count: 14).joined(separator: ",")), "Excess parameter fields rejected")
        check(!apply("EQNS." + Array(repeating: "0", count: 16).joined(separator: ",")), "Excess coefficient fields rejected")
        check(APRSDataDecoder.Equation(a: .greatestFiniteMagnitude, b: 1, c: 0).convert(2) == nil, "Scaling overflow remains unavailable")

        let before = packet(normal, seconds: 0)
        let labels = packet(message("N0SENS-7", "PARM.Battery"), seconds: 1)
        let equation = packet(message("N0SENS-7", "EQNS.0,.1,0"), seconds: 2)
        let after = packet(normal, seconds: 3)
        let changed = packet(message("N0SENS-7", "EQNS.0,2,0"), seconds: 4)
        let latest = packet(normal, seconds: 5)
        let other = packet(normal, source: "N0SENS-9", seconds: 5)
        let snapshot = APRSDataSnapshot(packets: [other,latest,changed,after,equation,labels,before])
        let station = snapshot.telemetry.first { $0.id == "N0SENS-7" }!
        check(station.samples.count == 3 && station.samples[0].definition.equation(0) == nil && station.samples[1].definition.equation(0)?.b == 0.1 && station.samples[2].definition.equation(0)?.b == 2, "Definitions apply in receive order without retroactive rescaling")
        check(snapshot.telemetry.first(where: { $0.id == "N0SENS-9" })!.definition.heard.isEmpty, "Stations and SSIDs never share definitions")
        let sameTime = APRSDataSnapshot(packets: [after, packet(message("N0SENS-7", "PARM.Order"), seconds: 3)])
        check(sameTime.telemetry[0].samples[0].definition.name(0) == "Order", "Equal receive timestamps preserve newest-first history ordering")
        let backwards = APRSDataSnapshot(packets: [before,labels])
        check(backwards.telemetry[0].samples[0].definition.name(0) == "Battery", "Retained arrival order survives a receiving clock rollback")
        let metadataOnly = APRSDataSnapshot(packets: [labels])
        check(metadataOnly.telemetry.count == 1 && metadataOnly.telemetry[0].samples.isEmpty, "Metadata-only stations remain visible without fabricated readings")
        let wrapped = packet("}N0IN-2>APRS:T#123,1,2,3,4,5,11111111", source: "GATE")
        let wrappedSnapshot = APRSDataSnapshot(packets: [wrapped])
        check(wrappedSnapshot.telemetry[0].id == "N0IN-2" && wrappedSnapshot.telemetry[0].samples[0].via == "GATE", "Third-party origin is separated from outer receiving source")
        check(APRSDataDecoder.envelope(packet("}GATE>APRS:}N0IN>APRS:T#123,1", source: "GATE")) == nil, "Nested wrappers are bounded and not recursively decoded")
        check(APRSDataSnapshot(packets: [before,before]).telemetry[0].samples.count == 1, "Repeated record IDs do not duplicate observations")
        let limit = (0..<500).map { packet("T#123,1", seconds: Double(500-$0)) }
        check(APRSDataSnapshot(packets: limit).telemetry[0].samples.count == 120, "Report plot history is bounded")
        check(APRSDataSnapshot(packets: Array(limit.prefix(400)) + [labels]).telemetry[0].definition.heard.isEmpty, "Packets beyond 400 retained entries are not silently consulted")

        check(APRSDataDecoder.BulletinAddress.parse("BLN0")?.kind == .general, "General bulletin address")
        check(APRSDataDecoder.BulletinAddress.parse("BLN4WX")?.group == "WX", "Group bulletin address")
        check(APRSDataDecoder.BulletinAddress.parse("BLNA")?.kind == .announcement, "Letter announcement address")
        check(APRSDataDecoder.BulletinAddress.parse("BLN1-0")?.group == "-0", "Group suffix must not be normalized as a callsign SSID")
        for bad in ["BLN", "BLN?", "BLNAWX", "BLN12LONGER", "BLN1A B", "QST", "NWS-WARN"] {
            check(APRSDataDecoder.BulletinAddress.parse(bad) == nil, "Unsupported bulletin address must not invent a category")
        }
        let bulletin = packet(message("BLN1", "First"), source: "N0BULL", seconds: 0)
        let replacement = packet(message("BLN1", "Updated"), source: "N0BULL", seconds: 1)
        let repeatPacket = packet(message("BLN1", "Updated"), source: "N0BULL", seconds: 2)
        let ackText = packet(message("BLN2", "ack001"), source: "N0BULL")
        let braceText = packet(message("BLN3", "Literal {ABC"), source: "N0BULL")
        let group = packet(message("BLN4WX", "PARM.is bulletin text"), source: "N0BULL")
        let announce = packet(message("BLNA", "Event tomorrow"), source: "N0BULL")
        let board = APRSDataSnapshot(packets: [repeatPacket,replacement,bulletin,ackText,braceText,group,announce])
        let line = board.bulletins.first { $0.address == "BLN1" }!
        check(line.text == "Updated" && line.copies == 2 && line.firstHeard == replacement.time && line.lastHeard == repeatPacket.time, "Replacement and repeat semantics stay per source/line/current text version")
        check(board.bulletins.first { $0.address == "BLN2" }?.text == "ack001", "ACK-like bulletin text remains literal")
        check(board.bulletins.first { $0.address == "BLN3" }?.text == "Literal {ABC", "Message-ID-like suffix in a bulletin remains literal")
        check(board.bulletins.first { $0.address == "BLN4WX" }?.kind == .group && board.telemetry.isEmpty, "Telemetry-like bulletin text does not configure telemetry")
        check(board.bulletins.map(\.address) == ["BLN1","BLN2","BLN3","BLN4WX","BLNA"], "Bulletin board sorts source and line IDs")
        check(APRSDataSnapshot(packets: [packet(message("BLN1", ""))]).bulletins[0].text.isEmpty, "Empty received line is retained without fabricating a withdrawal")
        check(APRSDataSnapshot(packets: [packet(message("BLN1-0", "Group"))]).bulletins[0].group == "-0", "Full decoder preserves group suffix")
        let issues = APRSDataSnapshot(packets: [packet("T#bad"),packet(message("N0OTHER", "PARM.Bad")),packet(message("BLN?", "bad")),packet(message("BLN1", "bad|text"))])
        check(issues.issues.count == 4 && issues.telemetry.isEmpty && issues.bulletins.isEmpty, "Malformed candidates stay inspectable without invented values")
        check(APRSDataSnapshot(packets: (0..<50).map { packet("T#bad", seconds: Double($0)) }).issues.count == 20, "Issue list bounded")
        check(APRSDataDecoder.portableBody(before) == normal && APRSDataDecoder.portableBody(bulletin) == bulletin.body && APRSDataDecoder.portableBody(packet(">ordinary")) == nil, "Relay enrichment includes complete relevant bodies only")
        let invalidTime = APRSPacket(source: "N0SENS", destination: "APRS", path: [], body: normal, time: Date(timeIntervalSince1970: .nan))!
        check(APRSDataSnapshot(packets: [invalidTime,before]).telemetry[0].samples.count == 1, "Non-finite receive time is excluded before ordering")
        print("PASS: \(checks) telemetry/bulletin assertions; bounded exact-source interpretation, decimals/MIC/missing channels, metadata provenance/scaling/bit sense, bulletin groups/replacement/literal content, wrappers and malformed data. No radio or RF.")
    }
}
