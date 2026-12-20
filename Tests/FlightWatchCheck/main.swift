import Foundation

func watch(_ input: String) -> FlightWatch {
    guard let result = FlightWatch(input: input) else {
        fatalError("Rejected watch \(input.debugDescription)")
    }
    return result
}

guard let flight = AirlineFlight(callsign: "AAL0123") else {
    fatalError("Missing airline for AAL0123")
}
precondition(flight.airline == "American Airlines")
precondition(flight.number == "AA123")
precondition(flight.title == "American Airlines · AA123")
precondition(AirlineFlight(callsign: nil) == nil)
precondition(AirlineFlight(callsign: "N123") == nil)
precondition(AirlineFlight(callsign: "KLM1023")?.number == "KL1023")

let american = watch("AA123")
for input in ["aa 123", "AAL123", "AAL0123", "AA-123"] {
    let candidate = watch(input)
    precondition(candidate.code == american.code, "Different saved codes for \(input) and AA123")
    precondition(candidate.label == "AA123")
    let restored = watch(candidate.code)
    precondition(restored.matches("AAL123") && restored.matches("AAL0123"))
}
for input in ["", "  \n", "???", "AA!123", "AA123/456", "this is not a flight",
              "AA0000", "12345", "AAL12345", "AA１２３", "AA123ABC"] {
    precondition(FlightWatch(input: input) == nil, "Accepted \(input.debugDescription)")
}
precondition(!american.matches(nil) && !american.matches("DAL123"))
precondition(!american.matches("AAL123A") && !american.matches("AAL1234"))
print("PASS airline title, equivalent watches, saved code round-trip and invalid input")

let suffix = watch("DAL123A")
precondition(suffix.matches("DAL123A") && watch(suffix.code).matches("DAL123A"))
precondition(!suffix.matches("DAL123") && !suffix.matches("DAL123B") && !suffix.matches("AAL123A"))
for (ticket, callsign) in [("B6123", "JBU123"), ("FX123", "FDX123"), ("5X123", "UPS123"),
                           ("9E123", "EDV123"), ("6E123", "IGO123")] {
    precondition(watch(ticket).matches(callsign), "Missed \(callsign) for \(ticket)")
    precondition(AirlineFlight(callsign: callsign)?.number == ticket)
}
precondition(watch("ZZZ123").matches("ZZZ0123") && AirlineFlight(callsign: "ZZZ123") == nil)
let number = watch("123")
precondition(number.matches("AAL0123") && number.matches("DAL123"))
precondition(!number.matches(nil) && !number.matches("N123") && !number.matches("AAL123A"))
precondition(!number.matches("AAL1234") && !number.matches("DAL1123"))
// N8 is an IATA designator in a ticket number, but N8123 over the air may be a US registration.
let national = watch("N8-123")
precondition(national.matches("NCR123") && !national.matches("N8123"))
for registration in ["N8123", "N8123AB"] {
    precondition(AirlineFlight(callsign: registration) == nil && !number.matches(registration))
}
print("PASS exact suffix and whole flight number across airlines")

typealias Track = (id: UInt32, callsign: String?)
var arrivals = FlightArrivals()
@MainActor func expect(_ watch: FlightWatch?, _ mapped: [Track], _ expected: [UInt32], line: UInt = #line) {
    let actual = arrivals.update(watch: watch, mapped: mapped)
    // Check multiplicity without assuming the order of simultaneous arrivals.
    precondition(actual.sorted() == expected.sorted(), "Line \(line) expected \(expected), got \(actual)")
}

let first: Track = (1, "AAL123")
let second: Track = (2, "DAL123")
let third: Track = (3, "AAL0123")
let privatePlane: Track = (4, "N123")
let initial = [first, second, third, privatePlane]
// Save on the setup screen, then start the map without the watched flight.
let saved = watch("AA123").code
let restored = watch(saved)
precondition(restored.summary == "American Airlines · AA123")
expect(restored, [], [])
expect(restored, [second, privatePlane], [])
expect(restored, [second, first], [1])
expect(restored, [second, first], [])
print("PASS save before tracking and alert on a later map update")
expect(nil, initial, [])
expect(american, initial, [1, 3])
expect(watch("AAL0123"), [third, first, second], [])
expect(number, initial, [1, 2, 3])
expect(number, initial, [])
expect(nil, initial, [])
expect(number, initial, [1, 2, 3])
print("PASS save with aircraft already mapped, change watch, clear and re-arm")

expect(number, [second, third], [])
expect(number, initial, [1])
expect(number, [], [])
expect(number, [(1, nil), second], [2])
expect(number, [first, second], [1])
// Loss of the callsign alone is not an exit from the map.
expect(number, [(1, nil), second], [])
expect(number, [first, second], [])
expect(number, [first, second, third], [3])
print("PASS independent re-entry, late identification and no repeated alerts while mapped")

arrivals = FlightArrivals()
expect(number, initial, [1, 2, 3])
precondition(arrivals.pending == [1, 2, 3])
arrivals.dismiss(1)
expect(number, initial, [])
precondition(arrivals.pending == [2, 3])
expect(number, [first, (2, "DAL124")], [])
precondition(arrivals.pending.isEmpty, "Stale or changed aircraft still in the queue")
expect(american, initial, [1, 3])
expect(nil, initial, [])
precondition(arrivals.pending.isEmpty)
print("PASS simultaneous banners, dismiss, expiry, callsign change and clear")
