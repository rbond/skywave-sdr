import Foundation
#if canImport(SkywaveSDR)
@testable import SkywaveSDR
#endif

@MainActor final class PacketRadio: BBLinkTransport {
    var onEvent: ((BBLinkTransportEvent) -> Void)?
    var usesAdapterStatus = true
    var mode = 2, band = 1, speed = 0, active = 1, display = 0
    var frequencies: [UInt32] = [146_520_000, 144_390_000]
    var modes = [0, 0], sources = [0, 0]
    var memoryChannels = [34, 57]
    var memoryFrequencies: [UInt32] = [147_000_000, 433_500_000]
    var memoryModes = [0, 2]
    var callFrequencies: [UInt32] = [146_520_000, 145_000_000]
    var callModes = [6, 0]
    var taggedMemoryReply = true
    var model = "TH-D74", firmware = "1.10"
    var commands: [String] = []
    var exits = 0
    var droppedExits = 0
    var dataPackets = 0
    var dataFrames: [[UInt8]] = []
    var dropped: Set<String> = []
    var ignored: Set<String> = []
    var rejected: Set<String> = []
    var hook: ((String) -> Void)?
    var deferDisconnect = false
    private var disconnectCompletion: (() -> Void)?
    let id = UUID()
    func scan() { onEvent?(.devices([.init(id: id, name: "B.B. Link QA")])) }
    func setForeground(_ foreground: Bool) {}
    func connect(_ id: UUID) {
        if usesAdapterStatus { onEvent?(.opened("B.B. Link")) }
        else { onEvent?(.radioOpened(name: "TH-D74 QA", address: [1, 2, 3, 4, 5, 6])) }
    }
    func disconnect(completion: @escaping () -> Void) {
        if deferDisconnect { disconnectCompletion = completion } else { completion() }
    }
    func finishDisconnect() { let completion = disconnectCompletion; disconnectCompletion = nil; completion?() }
    func write(_ bytes: [UInt8], completion: @escaping (Result<Void, Error>) -> Void) {
        if bytes == [0xC0, 0xFF, 0xC0] {
            exits += 1
            if droppedExits > 0 { droppedExits -= 1 } else { mode = 0 }
            completion(.success(())); return
        }
        if bytes == BBLinkProtocol.query(0xF1) {
            precondition(usesAdapterStatus, "Direct Kenwood must never receive B.B. Link hardware queries")
            completion(.success(()))
            onEvent?(.bytes([0xC0, 6, 0xF1, 1, 1, 2, 3, 4, 5, 6] + Array("TH-D74".utf8) + [0xC0])); return
        }
        if bytes.first == 0xC0 { dataPackets += 1; dataFrames.append(bytes); completion(.success(())); return }
        precondition(bytes.last == 13)
        let command = String(decoding: bytes.dropLast(), as: UTF8.self)
        if mode == 2 {
            precondition(command == "TN", "Configuration ASCII was sent before verifying KISS exit")
            commands.append(command); completion(.success(())); return
        }
        commands.append(command)
        completion(.success(()))
        if rejected.contains(command) { reply("N"); return }
        let parts = command.split(separator: " ", maxSplits: 1).map(String.init)
        let prefix = parts[0], values = parts.count == 2 ? parts[1].split(separator: ",").compactMap { UInt32($0) } : []
        let ignore = ignored.contains(command)
        let response: String
        switch prefix {
        case "ID": response = "ID \(model)"
        case "FV": response = "FV \(firmware)"
        case "TN":
            if values.count == 2, !ignore { mode = Int(values[0]); band = Int(values[1]) }
            response = "TN \(mode),\(band)"
        case "AS": if let value = values.first, !ignore { speed = Int(value) }; response = "AS \(speed)"
        case "BC": if let value = values.first, !ignore { active = Int(value) }; response = "BC \(active)"
        case "DL": precondition(values.isEmpty); response = "DL \(display)"
        case "MR":
            precondition(values.count == 1, "Memory channel selection must not be written")
            let b = Int(values[0]); response = taggedMemoryReply ? "MR \(b),\(memoryChannels[b])" : String(format: "MR %03d", memoryChannels[b])
        case "FO":
            precondition(values.count == 1, "Full VFO configuration must not be written")
            let b = Int(values[0])
            var fields = Array(repeating: "0", count: 21)
            fields[0] = String(b); fields[1] = String(frequencies[b]); fields[5] = String(modes[b]); fields[18] = "CQCQCQ  "
            response = "FO " + fields.joined(separator: ",")
        case "FQ", "MD", "VM":
            let b = Int(values[0]); precondition((0...1).contains(b))
            if values.count == 2, !ignore {
                if prefix == "VM" { sources[b] = Int(values[1]) }
                else {
                    precondition(sources[b] == 0, "Tuning or modulation was written against a saved channel")
                    if prefix == "FQ" { frequencies[b] = values[1] } else { modes[b] = Int(values[1]) }
                }
            }
            let frequency = sources[b] == 1 ? memoryFrequencies[b] : sources[b] == 2 ? callFrequencies[b] : frequencies[b]
            let mode = sources[b] == 1 ? memoryModes[b] : sources[b] == 2 ? callModes[b] : modes[b]
            response = "\(prefix) \(b),\(prefix == "FQ" ? frequency : UInt32(prefix == "MD" ? mode : sources[b]))"
        default: preconditionFailure("Unexpected packet command: \(command)")
        }
        hook?(command)
        if dropped.remove(command) != nil { return }
        reply(response)
    }
    func reply(_ text: String) { for byte in Array((text + "\r").utf8) { onEvent?(.bytes([byte])) } }
}
