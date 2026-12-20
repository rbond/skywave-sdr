import Foundation

/// ADS-B identifies the operating flight. A codeshare or an ATC-assigned
/// alphanumeric identifier cannot be turned into a ticket number from ADS-B.
struct AirlineFlight: Equatable, Sendable {
    let airline: String
    let number: String
    var title: String { "\(airline) · \(number)" }

    init?(callsign: String?) {
        guard let callsign, let flight = FlightCode(callsign),
              let carrier = flight.carrier else { return nil }
        airline = carrier.name
        number = flight.label
    }
}

struct FlightWatch: Equatable, Sendable {
    private let flight: FlightCode
    var code: String { flight.code }
    var label: String { flight.label }
    var summary: String {
        if flight.icao.isEmpty { return "Any airline · Flight \(label)" }
        if let carrier = flight.carrier { return "\(carrier.name) · \(label)" }
        return "ADS-B callsign · \(code)"
    }

    init?(input: String) {
        guard let flight = FlightCode(input, userInput: true) else { return nil }
        self.flight = flight
    }

    func matches(_ callsign: String?) -> Bool {
        guard let callsign, let other = FlightCode(callsign) else { return false }
        return flight.suffix == other.suffix && (flight.icao.isEmpty || flight.icao == other.icao)
    }
}

/// Only currently positioned aircraft belong here. A callsign can arrive
/// after a position, and each address can leave and re-enter independently.
struct FlightArrivals {
    private var watch: FlightWatch?
    private var announced = Set<UInt32>()
    private(set) var pending: [UInt32] = []

    mutating func dismiss(_ id: UInt32) {
        pending.removeAll { $0 == id }
    }

    @discardableResult
    mutating func update(watch: FlightWatch?, mapped: [(id: UInt32, callsign: String?)]) -> [UInt32] {
        if self.watch != watch {
            self.watch = watch
            announced.removeAll()
            pending.removeAll()
        }
        guard let watch else { return [] }
        announced.formIntersection(mapped.map(\.id))
        // Keep simultaneous matches in arrival order. Drop a pending banner
        // if the aircraft loses its fix or changes its flight ID.
        if !pending.isEmpty {
            let matches = Set(mapped.filter { watch.matches($0.callsign) }.map(\.id))
            pending.removeAll { !matches.contains($0) }
        }
        var arrivals: [UInt32] = []
        for track in mapped where !announced.contains(track.id) && watch.matches(track.callsign) {
            announced.insert(track.id)
            arrivals.append(track.id)
        }
        pending.append(contentsOf: arrivals)
        return arrivals
    }
}

private struct FlightCode: Equatable, Sendable {
    let icao: String
    let suffix: String
    var carrier: Carrier? { Carrier.byICAO[icao] }
    var code: String { icao + suffix }
    var label: String {
        // Preserve operational IDs like BAW42X verbatim.
        guard suffix.allSatisfy(\.isNumber), let carrier else { return code }
        return carrier.iata + suffix
    }

    init?(_ raw: String, userInput: Bool = false) {
        guard raw.utf8.count <= 32, raw.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let rest: Substring
        if userInput && text.allSatisfy(\.isNumber) {
            icao = ""
            rest = text[...]
        } else if text.count >= 4 && text.prefix(3).allSatisfy(\.isLetter) {
            // Even unlisted operators can be watched by their ICAO callsign.
            icao = String(text.prefix(3))
            rest = text.dropFirst(3)
        } else if let carrier = Carrier.byIATA[String(text.prefix(2))] {
            // A US registration such as N8123 is not National Airlines
            // flight 123. N8 is useful as user input for NCR flights only.
            if !userInput && carrier.iata == "N8" { return nil }
            icao = carrier.icao
            rest = text.dropFirst(2)
        } else {
            return nil
        }
        let part = rest.drop(while: { $0 == " " })
        let value = part.first == "-" ? part.dropFirst().drop(while: { $0 == " " }) : part
        let digits = value.prefix(while: \.isNumber)
        let letters = value.dropFirst(digits.count)
        guard (1...4).contains(digits.count), value.count <= 5,
              letters.count <= 2, letters.allSatisfy(\.isLetter),
              let number = Int(digits), number > 0 else { return nil }
        suffix = letters.isEmpty ? String(number) : String(value)
    }
}

private struct Carrier: Sendable {
    let icao: String
    let iata: String
    let name: String

    private init(_ icao: String, _ iata: String, _ name: String) {
        self.icao = icao
        self.iata = iata
        self.name = name
    }

    static let byICAO = Dictionary(uniqueKeysWithValues: carriers.map { ($0.icao, $0) })
    static let byIATA = Dictionary(uniqueKeysWithValues: carriers.map { ($0.iata, $0) })

    // Selected operator designators. Do not alias regional operators to
    // marketing partners or add ambiguous two-character codes.
    // https://www.aspm.faa.gov/aspmhelp/index/ASQP__Carrier_Codes_and_Names.html
    // https://www.iata.org/en/about/members/airline-list/
    private static let carriers: [Carrier] = [
        // United States, including regionals and cargo
        .init("AAL", "AA", "American Airlines"),
        .init("AAY", "G4", "Allegiant Air"),
        .init("ABX", "GB", "ABX Air"),
        .init("ASA", "AS", "Alaska Airlines"),
        .init("ASH", "YV", "Mesa Airlines"),
        .init("ATN", "8C", "Air Transport International"),
        .init("AWI", "ZW", "Air Wisconsin"),
        .init("CFS", "EM", "Empire Airlines"),
        .init("DAL", "DL", "Delta Air Lines"),
        .init("EDV", "9E", "Endeavor Air"),
        .init("ENY", "MQ", "Envoy Air"),
        .init("FDX", "FX", "FedEx Express"),
        .init("FFT", "F9", "Frontier Airlines"),
        .init("GJS", "G7", "GoJet Airlines"),
        .init("GTI", "5Y", "Atlas Air"),
        .init("GXA", "G6", "GlobalX"),
        .init("HAL", "HA", "Hawaiian Airlines"),
        .init("JBU", "B6", "JetBlue"),
        .init("JIA", "OH", "PSA Airlines"),
        .init("KAP", "9K", "Cape Air"),
        .init("CKS", "K4", "Kalitta Air"),
        .init("MXY", "MX", "Breeze Airways"),
        .init("NCR", "N8", "National Airlines"),
        .init("NKS", "NK", "Spirit Airlines"),
        .init("PAC", "PO", "Polar Air Cargo"),
        .init("PDT", "PT", "Piedmont Airlines"),
        .init("QXE", "QX", "Horizon Air"),
        .init("RPA", "YX", "Republic Airways"),
        .init("SCX", "SY", "Sun Country Airlines"),
        .init("SKW", "OO", "SkyWest Airlines"),
        .init("SWA", "WN", "Southwest Airlines"),
        .init("UAL", "UA", "United Airlines"),
        .init("UCA", "C5", "CommuteAir"),
        .init("UPS", "5X", "UPS Airlines"),
        .init("VXP", "XP", "Avelo Airlines"),

        // Canada, Latin America and the Caribbean
        .init("ACA", "AC", "Air Canada"),
        .init("AMX", "AM", "Aeroméxico"),
        .init("ARG", "AR", "Aerolíneas Argentinas"),
        .init("AVA", "AV", "Avianca"),
        .init("AZU", "AD", "Azul"),
        .init("BHS", "UP", "Bahamasair"),
        .init("BWA", "BW", "Caribbean Airlines"),
        .init("CJT", "W8", "Cargojet Airways"),
        .init("CMP", "CM", "Copa Airlines"),
        .init("FLE", "F8", "Flair Airlines"),
        .init("GLO", "G3", "GOL"),
        .init("JZA", "QK", "Jazz Aviation"),
        .init("LAN", "LA", "LATAM Airlines"),
        .init("LPE", "LP", "LATAM Peru"),
        .init("POE", "PD", "Porter Airlines"),
        .init("ROU", "RV", "Air Canada Rouge"),
        .init("TAM", "JJ", "LATAM Brasil"),
        .init("TSC", "TS", "Air Transat"),
        .init("VIV", "VB", "Viva Aerobus"),
        .init("VOI", "Y4", "Volaris"),
        .init("WJA", "WS", "WestJet"),
        .init("WEN", "WR", "WestJet Encore"),

        // Europe
        .init("AEE", "A3", "Aegean Airlines"),
        .init("AFR", "AF", "Air France"),
        .init("AHY", "J2", "Azerbaijan Airlines"),
        .init("AZA", "AZ", "ITA Airways"),
        .init("BAW", "BA", "British Airways"),
        .init("BEL", "SN", "Brussels Airlines"),
        .init("BTI", "BT", "airBaltic"),
        .init("CFG", "DE", "Condor"),
        .init("CLX", "CV", "Cargolux"),
        .init("DLH", "LH", "Lufthansa"),
        .init("EIN", "EI", "Aer Lingus"),
        .init("EJU", "EC", "easyJet Europe"),
        .init("ELY", "LY", "EL AL"),
        .init("EWG", "EW", "Eurowings"),
        .init("EZY", "U2", "easyJet"),
        .init("FIN", "AY", "Finnair"),
        .init("IBE", "IB", "Iberia"),
        .init("ICE", "FI", "Icelandair"),
        .init("KLM", "KL", "KLM"),
        .init("LOT", "LO", "LOT Polish Airlines"),
        .init("LGL", "LG", "Luxair"),
        .init("NOZ", "DY", "Norwegian"),
        .init("PGT", "PC", "Pegasus Airlines"),
        .init("ROT", "RO", "TAROM"),
        .init("RYR", "FR", "Ryanair"),
        .init("SAS", "SK", "Scandinavian Airlines"),
        .init("SWR", "LX", "Swiss International Air Lines"),
        .init("TAP", "TP", "TAP Air Portugal"),
        .init("THY", "TK", "Turkish Airlines"),
        .init("TOM", "BY", "TUI Airways"),
        .init("TRA", "HV", "Transavia"),
        .init("VIR", "VS", "Virgin Atlantic"),
        .init("VLG", "VY", "Vueling"),
        .init("WZZ", "W6", "Wizz Air"),
        .init("AUA", "OS", "Austrian Airlines"),

        // Asia, Africa, Middle East and Oceania
        .init("AIC", "AI", "Air India"),
        .init("ALK", "UL", "SriLankan Airlines"),
        .init("ANA", "NH", "All Nippon Airways"),
        .init("ANZ", "NZ", "Air New Zealand"),
        .init("AXM", "AK", "AirAsia"),
        .init("CAL", "CI", "China Airlines"),
        .init("CCA", "CA", "Air China"),
        .init("CES", "MU", "China Eastern Airlines"),
        .init("CPA", "CX", "Cathay Pacific"),
        .init("CSN", "CZ", "China Southern Airlines"),
        .init("ETD", "EY", "Etihad Airways"),
        .init("ETH", "ET", "Ethiopian Airlines"),
        .init("EVA", "BR", "EVA Air"),
        .init("FJI", "FJ", "Fiji Airways"),
        .init("GFA", "GF", "Gulf Air"),
        .init("IGO", "6E", "IndiGo"),
        .init("JAL", "JL", "Japan Airlines"),
        .init("JST", "JQ", "Jetstar"),
        .init("KAL", "KE", "Korean Air"),
        .init("KQA", "KQ", "Kenya Airways"),
        .init("MAS", "MH", "Malaysia Airlines"),
        .init("MSR", "MS", "Egyptair"),
        .init("OMA", "WY", "Oman Air"),
        .init("PAL", "PR", "Philippine Airlines"),
        .init("QFA", "QF", "Qantas"),
        .init("QTR", "QR", "Qatar Airways"),
        .init("RAM", "AT", "Royal Air Maroc"),
        .init("RJA", "RJ", "Royal Jordanian"),
        .init("SAA", "SA", "South African Airways"),
        .init("SIA", "SQ", "Singapore Airlines"),
        .init("SVA", "SV", "Saudia"),
        .init("THA", "TG", "Thai Airways"),
        .init("UAE", "EK", "Emirates"),
        .init("VOZ", "VA", "Virgin Australia"),
        .init("VNA", "VN", "Vietnam Airlines")
    ]
}
