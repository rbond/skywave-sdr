import Foundation

func check(_ location: String, _ hz: UInt32?, _ mode: ReceiverMode?, _ kind: NetDestination.Kind,
           _ notes: [String] = [], title: String = "Weekly net") {
    let result = NetDestination(title: title, location: location)
    precondition(result.frequency == hz && result.mode == mode && result.kind == kind && result.details == notes,
                 "Unexpected interpretation of \(location) — \(result)")
}

check("40 Meters – 7.275 Mhz (+/- 5 khz)", 7_275_000, .amateurLSB, .hf, ["±5 kHz"])
check("7.275 MHz LSB ±5 kHz", 7_275_000, .amateurLSB, .hf, ["±5 kHz"])
check("7.180 Mhz", 7_180_000, .amateurLSB, .hf)
check("14.265 MHz USB", 14_265_000, .amateurUSB, .hf)
check("7.12345 MHz USB", 7_123_450, .amateurUSB, .hf)
check("146.760- MHz Repeater (pl 107.2)", 146_760_000, .amateurFM, .vhf, ["Negative offset", "PL 107.2 Hz"])
check("146.760 MHz - PL 107.2", 146_760_000, .amateurFM, .vhf, ["Negative offset", "PL 107.2 Hz"])
check("W4ABC 146.820 MHz PL Tone: 146.2", 146_820_000, .amateurFM, .vhf, ["PL 146.2 Hz"])
check("COB1 145.490 - (Minus offset) 107.2 (tone) KK4ABC", 145_490_000, .amateurFM, .vhf, ["Negative offset", "PL 107.2 Hz"])
check("442.425 PL 107.2", 442_425_000, .amateurFM, .vhf, ["PL 107.2 Hz"])
check("146.475 MHz", 146_475_000, .amateurFM, .vhf, ["Simplex"], title: "Simplex net")
check("147.060 Repeater (pl 100 Hz)", 147_060_000, nil, .digital, ["PL 100 Hz"], title: "Weekly Net (Digital)")
check("REF003A", nil, nil, .digital)
check("Reflectors XRF002A, XRF310A, XRF555A", nil, nil, .digital)
check("W4ABC -STAR C", nil, nil, .digital, title: "D-STAR weather net")
check("EchoLink Conference Node *EXAMPLE* (480809)", nil, nil, .digital)
check("radio.example.org", nil, nil, .online)
check("https://example.org/146.820", nil, nil, .online)
check("W4ABC", nil, nil, .other)
check("7.120 MHz or 7.125 MHz", nil, nil, .other)
check("PL 107.2", nil, nil, .other, ["PL 107.2 Hz"])
check("123 Main Street, Unit 4, GA 30339", nil, nil, .other)
check("", nil, nil, .other)
check("9999.000 MHz", nil, nil, .other)
for invalid in ["nan", "1e6", "-1", "0.000", "2000.01", "145.1234567", ""] {
    precondition(NetDestination.hertz(invalid) == nil)
}

let radio = NetCalendar(id: "one", title: "Radio", account: "Local")
let second = NetCalendar(id: "two", title: "RADIO", account: "Cloud")
let personal = NetCalendar(id: "three", title: "Personal", account: "Local")
precondition(NetCalendar.selection(in: [radio, personal], preferred: nil) == radio.id)
precondition(NetCalendar.selection(in: [personal], preferred: nil) == nil)
precondition(NetCalendar.selection(in: [radio, second], preferred: nil) == nil)
precondition(NetCalendar.selection(in: [radio, second], preferred: second.id) == second.id)
precondition(NetCalendar.selection(in: [radio], preferred: "") == nil)
precondition(NetCalendar.selection(in: [radio], preferred: second.id) == nil)
let now = Date.now
func instance(_ date: Date) -> NetOccurrence {
    NetOccurrence(series: "a", title: "Weekly", location: "7.275 MHz", start: date, end: date.addingTimeInterval(3600))
}
let event = instance(now)
precondition(event.isLive(at: now) && !event.isLive(at: event.end))
precondition(event.id != instance(now.addingTimeInterval(7 * 86400)).id)
print("PASS  Net locations, frequency validation, calendar selection, recurrence identity and live boundaries")
