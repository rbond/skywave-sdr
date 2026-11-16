import Foundation

let start = ContinuousClock.now
var gps = GPSSignalData()

func navigationFrame(nextSubframe: Int, prn: Int = 7, receiverTime: Double = 2.0) -> String {
    let how = (nextSubframe << 7) | (1 << 2)
    var bytes = [UInt8](repeating: 0, count: 30)
    bytes[0] = 0x8b
    bytes[3] = UInt8(truncatingIfNeeded: how >> 16)
    bytes[4] = UInt8(truncatingIfNeeded: how >> 8)
    bytes[5] = UInt8(truncatingIfNeeded: how)
    return "$NAV,\(receiverTime),G\(String(format: "%02d", prn)),L1CA,\(prn),0,240,"
        + bytes.map { String(format: "%02x", $0) }.joined()
}

func nmea(_ body: String) -> String {
    "$" + body + String(format: "*%02X", body.utf8.reduce(UInt8(0), ^))
}

precondition(gps.liveClock(at: start) == nil)
gps.ingestTracking(navigationFrame(nextSubframe: 120), clockNow: start)
let first = gps.liveClock(at: start)!
precondition(first.satellite == "G07" && first.text(at: start) == "00:11:42 UTC")
precondition(first.text(at: start + .seconds(3)) == "00:11:45 UTC")

let delayed = start + .milliseconds(1300)
gps.ingestTracking(navigationFrame(nextSubframe: 120, prn: 12, receiverTime: 2.02), clockNow: delayed)
precondition(gps.liveClock(at: delayed) == first)
precondition(gps.liveClock(at: delayed)?.text(at: delayed) == "00:11:43 UTC")
gps.ingestTracking(navigationFrame(nextSubframe: 119, prn: 12, receiverTime: 1.0), clockNow: delayed)
precondition(gps.liveClock(at: delayed) == first)

let next = start + .seconds(7)
gps.ingestTracking(navigationFrame(nextSubframe: 121), clockNow: next)
let resynced = gps.liveClock(at: next)!
precondition(resynced.receivedAt == next && resynced.text(at: next) == "00:11:48 UTC")
let later = next + .seconds(19)
precondition(gps.liveClock(at: later) == nil && !resynced.isFresh(at: later))
precondition(resynced.text(at: later) == "00:12:07 UTC")

gps.ingestNMEA(nmea("GPGGA,235959.75,3748.246,N,12224.738,W,1,06,0.9,25.2,M,-30.2,M,,"), clockNow: later)
let fixClock = gps.liveClock(at: later)!
precondition(fixClock.satellite == nil && fixClock.text(at: later) == "23:59:59 UTC")
precondition(fixClock.text(at: later + .milliseconds(250)) == "00:00:00 UTC")
let macMidnight = Date(timeIntervalSince1970: 86_400)
precondition(fixClock.offsetFromMac(at: later, macTime: macMidnight) == -0.25)
precondition(fixClock.offsetFromMac(at: later + .milliseconds(500),
                                   macTime: macMidnight.addingTimeInterval(-0.25)) == 0.5)

gps.ingestNMEA(nmea("GPGGA,235960,3748.246,N,12224.738,W,1,06,0.9,25.2,M,-30.2,M,,"), clockNow: later)
let leap = gps.liveClock(at: later)!
precondition(leap.text(at: later) == "23:59:60 UTC")
precondition(leap.text(at: later + .seconds(1)) == "00:00:00 UTC")
precondition(leap.offsetFromMac(at: later, macTime: macMidnight) == nil)
precondition(leap.offsetFromMac(at: later + .seconds(1), macTime: macMidnight) == 0)
print("PASS: satellite clock ticks, resynchronizes, holds over, and compares with macOS across UTC midnight")
