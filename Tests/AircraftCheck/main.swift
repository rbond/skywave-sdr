import Foundation

// The independently published worked frames in The 1090 MHz Riddle
// (mode-s.org) are encoded here as synthetic 2 MS/s interleaved IQ.
private func waveform(_ hex: String) -> [UInt8] {
    let digits = Array(hex)
    let bytes = stride(from: 0, to: digits.count, by: 2).map {
        UInt8(String(digits[$0...($0 + 1)]), radix: 16)!
    }
    var powers = [UInt8](repeating: 128, count: 16)
    for pulse in [0, 2, 7, 9] { powers[pulse] = 208 }
    for byte in bytes {
        for bit in (0..<8).reversed() {
            powers.append(contentsOf: byte & (1 << bit) != 0 ? [208, 128] : [128, 208])
        }
    }
    return powers.flatMap { [$0, 128] }
}

let odd = waveform("8D40621D58C386435CC412692AD6")
let even = waveform("8D40621D58C382D690C8AC2863A7")
let identification = waveform("8D4840D6202CC371C32CE0576098")
let corrupted = waveform("8D4840D6202CC371C32CE0576099")
let silence = [UInt8](repeating: 128, count: 640)
let origin = Date(timeIntervalSince1970: 1_700_000_000)
var decoder = AircraftSignalDecoder()

let weakSignedIQ = identification.map { Int16($0 == 208 ? 700 : 0) }
let quantizedIQ = weakSignedIQ.map { UInt8((Int($0) + 32_768) >> 8) }
var quantizedDecoder = AircraftSignalDecoder()
quantizedDecoder.ingest(quantizedIQ, now: origin)
precondition(quantizedDecoder.messageCount == 0)

var signedDecoder = AircraftSignalDecoder()
Array(weakSignedIQ.prefix(188)).withUnsafeBytes { signedDecoder.ingestSigned16($0, now: origin) }
precondition(signedDecoder.messageCount == 0)
Array(weakSignedIQ.dropFirst(188)).withUnsafeBytes { signedDecoder.ingestSigned16($0, now: origin) }
precondition(signedDecoder.messageCount == 1)
precondition(signedDecoder.tracks(now: origin).first?.callsign == "KLM1023")
print("PASS: native signed I/Q decodes a weak ADS-B packet lost by the 8-bit conversion")

decoder.ingest(silence + Array(odd.prefix(188)), now: origin)
precondition(decoder.messageCount == 0)
decoder.ingest(Array(odd.dropFirst(188)) + silence, now: origin)
precondition(decoder.messageCount == 1)
precondition(decoder.tracks(now: origin).first?.position == nil)
decoder.ingest(even + silence, now: origin.addingTimeInterval(1))
guard let track = decoder.tracks(now: origin.addingTimeInterval(1)).first, let position = track.position else {
    fatalError("The recent even/odd airborne pair did not yield a map position.")
}
precondition(track.address == "40621D" && track.altitudeFeet == 38_000)
precondition(abs(position.latitude - 52.257202) < 0.0001 && abs(position.longitude - 3.919373) < 0.0001)
decoder.ingest(identification + corrupted + silence, now: origin.addingTimeInterval(2))
precondition(decoder.messageCount == 3)
precondition(decoder.tracks(now: origin.addingTimeInterval(2)).first(where: { $0.address == "4840D6" })?.callsign == "KLM1023")
decoder.ingest(odd + silence, now: origin.addingTimeInterval(5))
let updated = decoder.tracks(now: origin.addingTimeInterval(5)).first(where: { $0.id == track.id })
precondition(updated?.trail.count == 2)
precondition(decoder.tracks(now: origin.addingTimeInterval(51)).allSatisfy { $0.position == nil })
precondition(decoder.tracks(now: origin.addingTimeInterval(96)).isEmpty)

var stalePair = AircraftSignalDecoder()
stalePair.ingest(odd + silence, now: origin)
stalePair.ingest(even + silence, now: origin.addingTimeInterval(11))
precondition(stalePair.tracks(now: origin.addingTimeInterval(11)).first?.position == nil)
print("PASS: ADS-B synthetic IQ, USB block continuity, CRC rejection, callsign, altitude, CPR, and trail expiry")

// Type 19 examples A (ground vector) and B (airspeed) from The 1090 MHz Riddle, chapter 7.
var velocity = AircraftSignalDecoder()
velocity.ingest(waveform("8D485020994409940838175B284F") + silence, now: origin)
guard let ground = velocity.tracks(now: origin).first,
      let speed = ground.groundSpeedKnots, let heading = ground.trueTrackDegrees else {
    fatalError("The airborne ground vector was not decoded.")
}
precondition(abs(speed - 159.2) < 0.1 && abs(heading - 182.88) < 0.01)
precondition(ground.verticalRateFeetPerMinute == -832 && ground.verticalRateIsGNSS)
let expired = velocity.tracks(now: origin.addingTimeInterval(16)).first
precondition(expired != nil && expired?.groundSpeedKnots == nil && expired?.trueTrackDegrees == nil &&
             expired?.verticalRateFeetPerMinute == nil)

velocity.ingest(waveform("8DA05F219B06B6AF189400CBC33F") + silence, now: origin.addingTimeInterval(17))
guard let airspeed = velocity.tracks(now: origin.addingTimeInterval(17)).first(where: { $0.address == "A05F21" }) else {
    fatalError("The airborne airspeed frame was not decoded.")
}
precondition(airspeed.groundSpeedKnots == nil && airspeed.trueTrackDegrees == nil)
precondition(airspeed.verticalRateFeetPerMinute == -2_304 && !airspeed.verticalRateIsGNSS)

// Four-knot encoding: 12 knots west and 16 north, with a 64 ft/min barometric climb.
velocity.ingest(waveform("8D4850209A040400B008004CB60B") + silence, now: origin.addingTimeInterval(18))
let supersonic = velocity.tracks(now: origin.addingTimeInterval(18)).first
precondition(supersonic?.groundSpeedKnots == 20 && abs((supersonic?.trueTrackDegrees ?? 0) - 323.13) < 0.01)
precondition(supersonic?.verticalRateFeetPerMinute == 64 && supersonic?.verticalRateIsGNSS == false)

velocity.ingest(waveform("8D485020990001002004008C860A") + silence, now: origin.addingTimeInterval(19))
let stationary = velocity.tracks(now: origin.addingTimeInterval(19)).first
precondition(stationary?.groundSpeedKnots == 0 && stationary?.trueTrackDegrees == nil && stationary?.verticalRateFeetPerMinute == 0)

velocity.ingest(waveform("8D48502099000000A7FC006FCD91") + silence, now: origin.addingTimeInterval(20))
let unavailable = velocity.tracks(now: origin.addingTimeInterval(20)).first
precondition(unavailable != nil && unavailable?.groundSpeedKnots == nil && unavailable?.trueTrackDegrees == nil &&
             unavailable?.verticalRateFeetPerMinute == nil)
print("PASS: ADS-B ground speed, true track, vertical rate, missing and stale velocity fields")
