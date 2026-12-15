import Foundation

struct BluetoothHeartRate: Equatable, Sendable {
    let bpm: Int
    let contactDetected: Bool?
    let energyKJ: Int?
    let rrMilliseconds: [Double]

    var summary: String {
        var parts = ["\(bpm) bpm"]
        if let contactDetected { parts.append(contactDetected ? "Skin contact" : "Poor or no contact") }
        if let energyKJ { parts.append("\(energyKJ) kJ") }
        if !rrMilliseconds.isEmpty {
            let intervals = rrMilliseconds.map { String(Int($0.rounded())) }.joined(separator: ", ")
            parts.append("RR \(intervals) ms")
        }
        return parts.joined(separator: " · ")
    }
}

struct BluetoothDecodedValue: Equatable, Sendable {
    let summary: String
    let heartRate: BluetoothHeartRate?
}

/// Bluetooth SIG GATT characteristic values. Advertising service data uses a different format.
enum BluetoothValueDecoder {
    private static func shortID(_ uuid: String) -> String {
        let id = uuid.uppercased()
        // Only the Bluetooth base UUID can be shortened. Vendor UUIDs can share the same prefix.
        if id.hasPrefix("0000"), id.count == 8 || (id.count == 36 && id.hasSuffix("-0000-1000-8000-00805F9B34FB")) {
            return String(id.dropFirst(4).prefix(4))
        }
        return id
    }

    static func serviceName(_ uuid: String) -> String? {
        switch shortID(uuid) {
        case "1800": "Generic Access"
        case "1801": "Generic Attribute"
        case "1804": "Tx Power"
        case "1805": "Current Time"
        case "1809": "Health Thermometer"
        case "180A": "Device Information"
        case "180D": "Heart Rate"
        case "180F": "Battery"
        case "1812": "Human Interface Device"
        case "1814": "Running Speed and Cadence"
        case "1816": "Cycling Speed and Cadence"
        case "1818": "Cycling Power"
        case "181A": "Environmental Sensing"
        case "1826": "Fitness Machine"
        default: nil
        }
    }

    static func characteristicName(_ uuid: String) -> String? {
        switch shortID(uuid) {
        case "2A00": "Device Name"
        case "2A01": "Appearance"
        case "2A05": "Service Changed"
        case "2A07": "Tx Power Level"
        case "2A19": "Battery Level"
        case "2A1C": "Temperature Measurement"
        case "2A23": "System ID"
        case "2A24": "Model Number"
        case "2A25": "Serial Number"
        case "2A26": "Firmware Revision"
        case "2A27": "Hardware Revision"
        case "2A28": "Software Revision"
        case "2A29": "Manufacturer Name"
        case "2A2B": "Current Time"
        case "2A37": "Heart Rate Measurement"
        case "2A38": "Body Sensor Location"
        case "2A39": "Heart Rate Control Point"
        case "2A50": "PnP ID"
        case "2A53": "Running Speed and Cadence"
        case "2A5B": "Cycling Speed and Cadence"
        case "2A63": "Cycling Power Measurement"
        case "2A6D": "Pressure"
        case "2A6E": "Temperature"
        case "2A6F": "Humidity"
        default: nil
        }
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    static func decode(_ data: Data, uuid: String) -> BluetoothDecodedValue {
        let id = shortID(uuid)
        let bytes = Array(data)
        if id == "2A37", let measurement = heartRate(bytes) {
            return BluetoothDecodedValue(summary: measurement.summary, heartRate: measurement)
        }
        let summary = sensorValue(bytes, uuid: id) ?? (data.isEmpty ? "Empty value" : hex(data))
        return BluetoothDecodedValue(summary: summary, heartRate: nil)
    }

    private static func word(_ bytes: [UInt8], _ index: Int = 0) -> Int {
        Int(bytes[index]) | Int(bytes[index + 1]) << 8
    }

    // Heart Rate Service 1.0 §3.1.1. Check the whole layout before emitting a sample.
    private static func heartRate(_ bytes: [UInt8]) -> BluetoothHeartRate? {
        guard let flags = bytes.first, flags & 0xE0 == 0 else { return nil }
        let wide = flags & 1 != 0
        let hasEnergy = flags & 8 != 0
        let hasRR = flags & 16 != 0
        let energyStart = wide ? 3 : 2
        let rrStart = energyStart + (hasEnergy ? 2 : 0)
        let remaining = bytes.count - rrStart
        guard hasRR ? (remaining >= 2 && remaining.isMultiple(of: 2)) : remaining == 0 else { return nil }
        let intervals = stride(from: rrStart, to: bytes.count, by: 2).map {
            Double(word(bytes, $0)) * 1000 / 1024
        }
        return BluetoothHeartRate(
            bpm: wide ? word(bytes, 1) : Int(bytes[1]),
            contactDetected: flags & 4 == 0 ? nil : flags & 2 != 0,
            energyKJ: hasEnergy ? word(bytes, energyStart) : nil,
            rrMilliseconds: intervals
        )
    }

    // Units, ranges and unknown values follow the Bluetooth SIG GATT Specification Supplement.
    private static func sensorValue(_ bytes: [UInt8], uuid: String) -> String? {
        switch uuid {
        case "2A00", "2A24", "2A25", "2A26", "2A27", "2A28", "2A29":
            guard let text = String(bytes: bytes, encoding: .utf8),
                  !text.trimmingCharacters(in: .whitespaces).isEmpty,
                  text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
            return text
        case "2A07" where bytes.count == 1:
            let power = Int8(bitPattern: bytes[0])
            return (-100...20).contains(power) ? "\(power) dBm" : nil
        case "2A19" where bytes.count == 1 && bytes[0] <= 100:
            return "\(bytes[0])%"
        case "2A38" where bytes.count == 1 && bytes[0] <= 6:
            return ["Other", "Chest", "Wrist", "Finger", "Hand", "Ear lobe", "Foot"][Int(bytes[0])]
        case "2A6D" where bytes.count == 4:
            let pressure = word(bytes) | word(bytes, 2) << 16
            return String(format: "%.1f Pa", Double(pressure) / 10)
        case "2A6E" where bytes.count == 2:
            let temperature = Int16(truncatingIfNeeded: word(bytes))
            if temperature == .min { return "Unknown" }
            guard temperature >= -27315 else { return nil }
            return String(format: "%.2f °C", Double(temperature) / 100)
        case "2A6F" where bytes.count == 2:
            let humidity = word(bytes)
            if humidity == 0xFFFF { return "Unknown" }
            guard humidity <= 10000 else { return nil }
            return String(format: "%.2f%%", Double(humidity) / 100)
        default:
            return nil
        }
    }
}
