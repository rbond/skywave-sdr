import AppKit
import Foundation
@testable import SkywaveSDR

@_cdecl("aprs_position_native_check_main") func aprsPositionNativeCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        do {
            var checks = 0
            func check(_ condition: @autoclosure () -> Bool, _ message: String) {
                checks += 1; precondition(condition(), message)
            }
            let body = #"`p<jl"xK\>"7n} Mobile^"# + "\r"
            let now = Date.now
            let packet = APRSPacket(tnc2: "KM4YSC-2>S3UW6U,WIDE1-1,WIDE2-1:" + body, time: now)!
            let position = packet.position!
            var history = APRSStationHistory(); history.receive(packet)
            var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(APRSDirectArchive(version: 1, history: history, packetCount: 123))) as! [String: Any]
            var savedHistory = json["history"] as! [String: Any]
            var oldPacket = try JSONSerialization.jsonObject(with: JSONEncoder().encode(packet)) as! [String: Any]
            oldPacket.removeValue(forKey: "position")
            var stations = savedHistory["stations"] as! [String: [String: Any]]
            stations[packet.station]?["packet"] = oldPacket
            stations[packet.station]?.removeValue(forKey: "position")
            stations[packet.station]?["trail"] = []
            savedHistory["stations"] = stations; savedHistory["recent"] = [oldPacket]; json["history"] = savedHistory
            let data = try JSONSerialization.data(withJSONObject: json)
            let suite = "APRSPositionQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
            defer { prefs.removePersistentDomain(forName: suite) }
            for origin in [APRSMessageOrigin.usb, .sdr, .radtel] {
                let key = "localAPRS.\(origin.rawValue).history"
                prefs.set(data, forKey: key)
                let tools = APRSLocalToolsStore(origin: origin, inbox: APRSMessageInbox(historyURL: nil), preferences: prefs, observesLifecycle: false)
                check(tools.storageError == nil && tools.history.stations[packet.station]?.position == position, "USB/SDR/Radtel production store repairs old archive")
                check(tools.packetCount == 123 && tools.sessionPacketCount == 0 && !tools.isReceiving, "Archive repair never implies live reception")
                check(tools.history.stationCSV.contains(String(position.latitude)), "CSV exposes recovered position")
                check(tools.history.tnc2Export == "KM4YSC-2>S3UW6U,WIDE1-1,WIDE2-1:" + body + "\n", "TNC2 export preserves exact raw payload bytes")
                tools.flushHistory()
                let saved = try JSONDecoder().decode(APRSDirectArchive.self, from: prefs.data(forKey: key)!)
                check(saved.valid && saved.packetCount == 123 && saved.history.stations[packet.station]?.trail.count == 1, "Repaired archive retains version, counts and validity")
            }
            prefs.set(data, forKey: "directAPRSHistory")
            let restored = BBLinkAPRSSession(transport: PacketRadio(), preferences: prefs, startTimers: false)
            check(restored.storageError == nil && restored.packetCount == 123 && restored.history.stations[packet.station]?.position == position,
                  "Direct iPhone B.B. Link and native Mac Bluetooth use the same repaired archive")
            for adapter in [false, true] {
                let radio = PacketRadio(); radio.usesAdapterStatus = adapter
                let livePrefs = UserDefaults(suiteName: "\(suite).\(adapter)")!
                defer { livePrefs.removePersistentDomain(forName: "\(suite).\(adapter)") }
                let link = BBLinkAPRSSession(transport: radio, preferences: livePrefs, startTimers: false, now: { now })
                link.connect(.init(id: radio.id, name: "Mic-E QA"), allowTransmit: false)
                func address(_ name: String, flags: UInt8) -> [UInt8] {
                    name.padding(toLength: 6, withPad: " ", startingAt: 0).utf8.map { $0 << 1 } + [flags]
                }
                let ax25 = address("S3UW6U", flags: 0x60) + address("KM4YSC", flags: 0x65) + [3, 0xf0] + Array(body.utf8)
                for byte in KISSFrame.data(ax25) { radio.onEvent?(.bytes([byte])) }
                check(link.packetCount == 1 && link.history.stations[packet.station]?.position == position, "Direct Mac/iPhone Bluetooth notifications decode Mic-E")
                check(radio.dataPackets == 0 && radio.commands.isEmpty, "Position decoding sends no radio packets or control commands")
                let mac = MacKenwoodBluetoothAPRS(link: link, preferences: livePrefs, observesSleep: false)
                let snapshot = mac.remoteSnapshot()
                check(snapshot.valid && snapshot.stations.first?.latitude == position.latitude && snapshot.stations.first?.longitude == position.longitude,
                      "Through Mac station snapshots carry Mic-E coordinates over the existing protocol")
                let roundTrip = try JSONDecoder().decode(RemoteAPRSState.self, from: JSONEncoder().encode(snapshot))
                check(roundTrip.stations.first?.positionAt == now && roundTrip.stations.first?.trail?.count == 1, "Phone relay retains position time and trail")
                link.stop()
            }
            // Optional owner-only verification reads existing preferences without
            // opening a radio or writing back to the user's history.
            if let option = CommandLine.arguments.first(where: { $0.hasPrefix("--preferences=") }) {
                let path = String(option.dropFirst("--preferences=".count))
                let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: URL(fileURLWithPath: path)), format: nil) as! [String: Any]
                var archives = 0, recovered = false
                for (key, value) in plist where key.lowercased().contains("aprs") && key.lowercased().contains("history") {
                    guard let data = value as? Data else { continue }
                    let archive = try JSONDecoder().decode(APRSDirectArchive.self, from: data)
                    check(archive.valid, "Actual saved APRS archive remains valid: \(key)")
                    archives += 1
                    if let station = archive.history.stations["KM4YSC-2"] {
                        check(station.position.map { abs($0.latitude - position.latitude) < 1e-9 && abs($0.longitude - position.longitude) < 1e-9 } == true,
                              "Actual KM4YSC-2 saved station recovers its GPS location")
                        recovered = true
                    }
                }
                check(recovered && archives > 0, "Owner history includes the diagnosed station")
                print("PASS: read-only recovery of KM4YSC-2 from \(archives) actual saved archives")
            }
            print("PASS: \(checks) native archive, export, direct Bluetooth and phone relay checks")
            return 0
        } catch { print("FAIL: \(error)"); return 1 }
    }
}
