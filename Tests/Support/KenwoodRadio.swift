import Foundation
#if canImport(SkywaveSDR)
@testable import SkywaveSDR
#endif

final class TestKenwoodTransport: SerialPacketTransport, @unchecked Sendable {
    static func packetSettings(mode: KenwoodTNCMode, band: KenwoodBand = .b) -> KenwoodSettings {
        KenwoodSettings(model: "TH-D74", firmware: "1.10", mode: mode, band: band, speed: .baud1200,
            bands: [.a: KenwoodBandSettings(frequency: 144_390_000, memoryMode: 0, modulation: 0, squelch: 1, power: .low),
                    .b: KenwoodBandSettings(frequency: 144_390_000, memoryMode: 0, modulation: 0, squelch: 1, power: .high)],
            beaconControl: 0, kissOnUSB: mode == .kiss)
    }

    static func nmea(_ body: String) -> String { "$" + body + String(format: "*%02X", body.utf8.reduce(UInt8(0), ^)) }
    static var currentGPSReports: String {
        let format = DateFormatter(); format.locale = Locale(identifier: "en_US_POSIX"); format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "HHmmss"; let time = format.string(from: Date())
        format.dateFormat = "ddMMyy"; let date = format.string(from: Date())
        return ["GPRMC,\(time),A,4807.038,N,01131.000,E,0,0,\(date),,,A",
                "GPGGA,\(time),4807.038,N,01131.000,E,1,06,0.9,545.4,M,46.9,M,,",
                "GPGSA,A,3,03,08,,,,,,,,,,,1.4,0.9,1.1",
                "GPGSV,1,1,02,03,19,178,32,08,62,083,44"].map(nmea).joined(separator: "\r")
    }
    let lock = NSLock()
    var mode = 0
    var rejectsRedundantOff = false
    // Simulated prerequisite for exercising single-band handoff and recovery.
    var requiresActivePacketBand = false
    var requiresActiveTuningBand = false
    var band = 0
    var speed = 0
    var frequencies = [0: UInt32(144_390_000), 1: UInt32(433_000_000)]
    var memories = [0: 0, 1: 0]
    var modulations = [0: 0, 1: 0]
    var beacon = 0
    var kissUSB = true
    // Menu route changed while TN still reports the previous active KISS mode.
    var kissUSBNeedsRestart = false
    var model = "TH-D74"
    var commands: [String] = []
    var unsupported: Set<String> = []
    var ignoreNextSet: String?
    var stall: Set<String> = []
    var closed = false
    var allowPacketWrites = false
    var packetWrites: [[UInt8]] = []
    var failReads = false
    var settleAfterExit = Duration.zero
    var busyReplies: [String: Int] = [:]
    var dropReplies: [String: Int] = [:]
    var unfinishedKISSFrame = false
    var gpsMode = [1, 0]
    var gpsSentences = [0, 0, 0, 1, 0, 0]
    var gpsSentence: String?
    var ifOutput = 0
    var controlBand = 0
    var dualBand = 0
    var squelches = [0: 2, 1: 3]
    var squelchWriteModes: [Int] = []
    var powers = [0: 2, 1: 0]
    var memoryChannels = [0: 12, 1: 34]
    var channelFrequencies: [Int: UInt32] = [:]
    var channelModulations: [Int: Int] = [:]
    var batteryLevel = 3
    var vfoFrequencies: [Int: UInt32] = [0: 145_000_000, 1: 146_520_000]
    var memoryFrequencies: [Int: UInt32] = [:]
    var vfoModulations = [0: 0, 1: 0]
    var memoryModulations: [Int: Int] = [:]
    private var readyAt = ContinuousClock.now
    private var bytes: [UInt8] = []

    func write(_ data: [UInt8]) throws {
        lock.withLock {
            if data == [0xC0, 0xFF, 0xC0] {
                commands.append("KISS_RETURN")
                if mode == 2 && kissUSB && !kissUSBNeedsRestart {
                    mode = 0
                    readyAt = ContinuousClock.now.advanced(by: settleAfterExit)
                    if unfinishedKISSFrame { bytes += [0xC0, 0, 0x82, 0xA0] }
                }
                return
            }
            if data.first == 0xC0 {
                precondition(allowPacketWrites, "Setup attempted to transmit a KISS data packet")
                packetWrites.append(data); return
            }
            precondition(data.last == 13)
            let command = String(decoding: data.dropLast(), as: UTF8.self)
            let parts = command.split(separator: " ", maxSplits: 1)
            let name = String(parts[0])
            precondition(["ID", "FV", "TN", "AS", "FQ", "VM", "MD", "PT", "GP", "GS", "IO", "BC", "DL", "SQ", "BL", "PC", "MR", "FO"].contains(name), "Unexpected command \(command)")
            commands.append(command)
            if mode == 2 && kissUSB && !kissUSBNeedsRestart { return }
            if ContinuousClock.now < readyAt { return }
            if let remaining = dropReplies[command], remaining > 0 { dropReplies[command] = remaining - 1; return }
            if let remaining = busyReplies[command], remaining > 0 {
                busyReplies[command] = remaining - 1
                reply("?"); return
            }
            if stall.contains(command) { return }
            if unsupported.contains(command) { reply("N"); return }
            let values = parts.count == 2 ? parts[1].split(separator: ",").compactMap { UInt32($0) } : []
            let ignore = ignoreNextSet == name && (["AS", "PT", "IO", "BC", "DL"].contains(name) ? values.count == 1 : values.count == 2)
            if ignore { ignoreNextSet = nil }
            switch name {
            case "PC":
                let b = Int(values[0])
                if values.count == 2, !ignore { powers[b] = Int(values[1]) }
                reply("PC \(b),\(powers[b] ?? 9)")
            case "FO":
                precondition(values.count == 1, "Configuration wrote an unvalidated raw VFO block")
                let b = Int(values[0]); var fields = Array(repeating: "0", count: 21)
                fields[0] = String(b)
                fields[1] = String(memories[b] == 0 ? frequencies[b]! : vfoFrequencies[b]!)
                fields[5] = String(memories[b] == 0 ? modulations[b]! : vfoModulations[b]!)
                reply("FO " + fields.joined(separator: ","))
            case "MR":
                let b = Int(values[0])
                guard memories[b] == 1 else { reply("N"); return }
                if values.count == 2, !ignore {
                    if let old = memoryChannels[b] { channelFrequencies[old] = frequencies[b]; channelModulations[old] = modulations[b] }
                    let next = Int(values[1]); memoryChannels[b] = next
                    frequencies[b] = channelFrequencies[next] ?? memoryFrequencies[b] ?? frequencies[b]
                    modulations[b] = channelModulations[next] ?? memoryModulations[b] ?? modulations[b]
                }
                reply(String(format: "MR %03d", memoryChannels[b] ?? 0))
            case "BL":
                precondition(parts.count == 1, "Battery query attempted a setting write")
                reply("BL \(batteryLevel)")
            case "IO":
                if values.count == 1, !ignore { ifOutput = Int(values[0]) }
                reply("IO \(ifOutput)")
            case "BC":
                if values.count == 1, !ignore { controlBand = Int(values[0]) }
                reply("BC \(controlBand)")
            case "DL":
                if values.count == 1, !ignore { dualBand = Int(values[0]) }
                reply("DL \(dualBand)")
            case "SQ":
                guard let b = values.first.map(Int.init) else { reply("N"); return }
                if requiresActiveTuningBand && dualBand == 1 && values.count == 2 && b != controlBand { reply("?"); return }
                if values.count == 2 {
                    squelchWriteModes.append(mode)
                    if !ignore { squelches[b] = Int(values[1]) }
                }
                reply("SQ \(b),\(squelches[b] ?? 0)")
            case "GP":
                if values.count == 2, !ignore { gpsMode = values.map(Int.init) }
                reply("GP " + gpsMode.map(String.init).joined(separator: ","))
            case "GS":
                if values.count == 6, !ignore { gpsSentences = values.map(Int.init) }
                reply("GS " + gpsSentences.map(String.init).joined(separator: ","))
            case "ID": reply("ID \(model)")
            case "FV": reply("FV 1.11")
            case "TN":
                if rejectsRedundantOff, values.count == 2, mode == 0, values[0] == 0, Int(values[1]) == band { reply("N"); return }
                if requiresActivePacketBand, dualBand == 1, values.count == 2, values[0] != 0,
                   Int(values[1]) != controlBand { reply("N"); return }
                if values.count == 2, !ignore {
                    mode = Int(values[0]); band = Int(values[1]); kissUSBNeedsRestart = false
                }
                reply("TN \(mode),\(band)")
            case "AS":
                if values.count == 1, !ignore { speed = Int(values[0]) }
                reply("AS \(speed)")
            case "PT":
                if values.count == 1, !ignore { beacon = Int(values[0]) }
                reply("PT \(beacon)")
            case "FQ", "VM", "MD":
                guard let first = values.first else { reply("N"); return }
                let b = Int(first)
                if requiresActiveTuningBand && dualBand == 1 && values.count == 2 && b != controlBand { reply("?"); return }
                if values.count == 2, !ignore {
                    if name == "FQ" { precondition(memories[b] == 0, "A memory channel was programmed"); frequencies[b] = values[1] }
                    if name == "VM" {
                        let next = Int(values[1])
                        if memories[b] != 0 && next == 0 {
                            memoryFrequencies[b] = frequencies[b]; memoryModulations[b] = modulations[b]
                            frequencies[b] = vfoFrequencies[b]; modulations[b] = vfoModulations[b]
                        } else if memories[b] == 0 && next != 0 {
                            vfoFrequencies[b] = frequencies[b]; vfoModulations[b] = modulations[b]
                            frequencies[b] = memoryFrequencies[b] ?? frequencies[b]; modulations[b] = memoryModulations[b] ?? modulations[b]
                        }
                        memories[b] = next
                    }
                    if name == "MD" { precondition(memories[b] == 0, "A memory mode was programmed"); modulations[b] = Int(values[1]) }
                }
                if name == "FQ" { reply(String(format: "FQ %d,%010u", b, frequencies[b] ?? 0)) }
                if name == "VM" { reply("VM \(b),\(memories[b] ?? 0)") }
                if name == "MD" { reply("MD \(b),\(modulations[b] ?? 0)") }
            default: preconditionFailure()
            }
        }
    }
    func enqueuePacket(_ data: [UInt8]) { lock.withLock { bytes += data } }
    private func reply(_ text: String) { bytes += Array((text + "\r").utf8) }
    func read() throws -> [UInt8]? {
        Thread.sleep(forTimeInterval: 0.001)
        return try lock.withLock {
            if failReads { throw SerialPacketError.unavailable }
            if bytes.isEmpty, mode != 2 || !kissUSB, gpsMode == [1, 1],
               gpsSentences[0] == 1 || gpsSentences[4] == 1, let gpsSentence {
                bytes += Array((gpsSentence + "\r").utf8)
            }
            guard !bytes.isEmpty else { return nil }
            let result = Array(bytes.prefix(3)); bytes.removeFirst(result.count); return result
        }
    }
    func close() { lock.withLock { closed = true } }
    func session(timeout: Duration = .milliseconds(80)) -> KenwoodControlSession {
        KenwoodControlSession(transport: self, timeout: timeout, kissCheck: .milliseconds(20),
                              transitionWait: .milliseconds(20), retryWait: .milliseconds(5))
    }
}
