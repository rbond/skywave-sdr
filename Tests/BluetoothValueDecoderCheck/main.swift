import Foundation

typealias Decoder = BluetoothValueDecoder

func value(_ bytes: [UInt8], _ uuid: String = "2A37") -> BluetoothDecodedValue {
    Decoder.decode(Data(bytes), uuid: uuid)
}

let heartUUID = "00002a37-0000-1000-8000-00805f9b34fb"
precondition(Decoder.serviceName("180d") == "Heart Rate")
precondition(Decoder.characteristicName("00002A37") == "Heart Rate Measurement")
precondition(Decoder.characteristicName(heartUUID) == "Heart Rate Measurement")
precondition(Decoder.serviceName("FFFF") == nil)
precondition(Decoder.characteristicName("FFFF") == nil)

let simple = value([0, 84])
precondition(simple.summary == "84 bpm")
precondition(simple.heartRate == BluetoothHeartRate(
    bpm: 84, contactDetected: nil, energyKJ: nil, rrMilliseconds: []))
precondition(value([2, 75]).heartRate?.contactDetected == nil)
precondition(value([4, 75]).heartRate?.contactDetected == false)
precondition(value([6, 75]).heartRate?.contactDetected == true)
precondition(value([1, 0, 1]).heartRate?.bpm == 256)
precondition(value([8, 60, 255, 255]).heartRate?.energyKJ == 65535)
precondition(value([16, 60, 0, 4]).heartRate?.rrMilliseconds == [1000])

let complete: [UInt8] = [0x1F, 0x2C, 1, 0x34, 0x12, 0, 1, 205, 0]
let full = value(complete, heartUUID)
precondition(full.heartRate == BluetoothHeartRate(
    bpm: 300, contactDetected: true, energyKJ: 4660, rrMilliseconds: [250, 200.1953125]))
precondition(full.summary == "300 bpm · Skin contact · 4660 kJ · RR 250, 200 ms")
precondition(Decoder.decode(Data([42] + complete).dropFirst(), uuid: "2A37") == full)

// Invalid layouts must not emit partial samples. Exercise every combination of flags and short lengths.
for flags in UInt8.min...UInt8.max {
    let header = (flags & 1 == 0 ? 2 : 3) + (flags & 8 == 0 ? 0 : 2)
    for length in 1...12 {
        let bytes = [flags] + Array(repeating: UInt8(0x5A), count: length - 1)
        let validLengths = flags & 16 == 0 ? [header] : [header + 2, header + 4, header + 6, header + 8, header + 10]
        let decoded = value(bytes)
        let valid = flags < 32 && validLengths.contains(length)
        precondition((decoded.heartRate != nil) == valid)
        if !valid { precondition(decoded.summary == Decoder.hex(Data(bytes))) }
    }
}

precondition(value([]).summary == "Empty value")
precondition(value([0, 84], "00002A37-0000-1000-8000-00805F9B34FC").heartRate == nil)
precondition(value([0, 84], "180D").heartRate == nil)
precondition(value([0, 0xDE, 0xAD, 255], "FFFF").summary == "00 DE AD FF")
precondition(value([65, 66], "FFFF").summary == "41 42")
precondition(value([2], "2A38").summary == "Wrist")
precondition(value([7], "2A38").summary == "07")
precondition(value([96], "2A19").summary == "96%")
precondition(value([101], "2A19").summary == "65")
precondition(value([80, 90], "2A19").summary == "50 5A")
precondition(value([252], "2A07").summary == "-4 dBm")
precondition(value([21], "2A07").summary == "15")
precondition(value([0x02, 0x76, 0x0F, 0], "2A6D").summary == "101325.0 Pa")
precondition(value([0x2E, 0xFB], "2A6E").summary == "-12.34 °C")
precondition(value([0, 0x80], "2A6E").summary == "Unknown")
precondition(value([1, 0x80], "2A6E").summary == "01 80")
precondition(value([0x10, 0x27], "2A6F").summary == "100.00%")
precondition(value([0x11, 0x27], "2A6F").summary == "11 27")
precondition(value([255, 255], "2A6F").summary == "Unknown")

for id in ["2A00", "2A24", "2A25", "2A26", "2A27", "2A28", "2A29"] {
    let model = "fēnix 7X"
    precondition(Decoder.decode(Data(model.utf8), uuid: id).summary == model)
    for unsafe in ["\n", "\u{202E}", "\u{2028}", "\u{0000}", "\u{7F}"] {
        let data = Data("Visible\(unsafe)Hidden".utf8)
        precondition(Decoder.decode(data, uuid: id).summary == Decoder.hex(data))
    }
    precondition(value([255, 255], id).summary == "FF FF")
}

print("Bluetooth GATT decoder checks passed, including 3,072 heart rate flag and length combinations.")
