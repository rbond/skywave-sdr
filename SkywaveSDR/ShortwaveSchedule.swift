import Foundation

struct ShortwaveBroadcast: Codable, Identifiable, Sendable {
    let id: Int
    let frequency: UInt32
    let startMinute: Int
    let endMinute: Int
    let firstDay: Date
    let lastDay: Date
    let weekdays: String
    let broadcaster: String
    let site: String
    let languages: [String]
    let target: String
    let zones: [Int]
    let modulation: String
    var powerKW: Int? = nil
    var transmitter: SpectrumLocation? = nil
    var country: String? = nil

    var timeLabel: String {
        func clock(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }
        return "\(clock(startMinute))–\(clock(endMinute)) UTC"
    }

    var mode: ReceiverMode? {
        switch modulation {
        case "D": ReceiverMode.shortwaveRange.contains(frequency) ? .shortwaveAM : .broadcastAM
        case "T": .amateurUSB
        default: nil
        }
    }

    func hasRemainingAirtime(at time: Date) -> Bool {
        let calendar = ShortwaveSchedule.utc
        for offset in 0..<7 {
            let day = lastDay.addingTimeInterval(-86_400 * Double(offset))
            guard day >= firstDay else { return false }
            if weekdays.contains(String(calendar.component(.weekday, from: day))) {
                let end = endMinute + (endMinute < startMinute ? 1440 : 0)
                return time < day.addingTimeInterval(Double(end * 60))
            }
        }
        return false
    }

    func isOnAir(at time: Date) -> Bool {
        let calendar = ShortwaveSchedule.utc
        let hour = calendar.component(.hour, from: time)
        let minute = hour * 60 + calendar.component(.minute, from: time)
        var day = calendar.startOfDay(for: time)
        if endMinute < startMinute {
            guard minute >= startMinute || minute < endMinute else { return false }
            if minute < endMinute { day = day.addingTimeInterval(-86_400) }
        } else {
            guard (startMinute..<endMinute).contains(minute) else { return false }
        }
        return (firstDay...lastDay).contains(day) &&
            weekdays.contains(String(calendar.component(.weekday, from: day)))
    }
}

struct ShortwaveSchedule: Codable, Sendable {
    let season: String
    let downloaded: Date
    let broadcasts: [ShortwaveBroadcast]

    static let source = URL(string: "https://new.hfcc.org/data/index.phtml")!
    static let zoneChart = URL(string: "https://www.itu.int/en/itu-r/terrestrial/brific/BRIFIC/Preface/PREFACE_EN.pdf")!
    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    static func season(at time: Date) -> String {
        let year = utc.component(.year, from: time)
        func lastSunday(_ month: Int) -> Date {
            let lastDay = utc.date(from: DateComponents(year: year, month: month, day: 31))!
            return lastDay.addingTimeInterval(-86_400 * Double(utc.component(.weekday, from: lastDay) - 1))
        }
        if time < lastSunday(3) { return String(format: "B%02d", (year - 1) % 100) }
        return String(format: "%@%02d", time < lastSunday(10) ? "A" : "B", year % 100)
    }

    private static var cache: URL {
        URL.cachesDirectory.appendingPathComponent("Skywave SDR/Shortwave Schedule.json")
    }

    static func cached() async -> Self? {
        await Task.detached(priority: .utility) {
            guard let data = try? WSPRFiles.read(cache, maxBytes: 8_000_000) else { return nil }
            return try? JSONDecoder().decode(Self.self, from: data)
        }.value
    }

    static func refresh() async throws -> Self {
        let now = Date()
        let season = season(at: now)
        let slug = season.lowercased()
        let url = URL(string: "https://new.hfcc.org/data/\(slug)/\(slug)allx2.zip")!
        let (file, response) = try await URLSession.shared.download(for: URLRequest(url: url, timeoutInterval: 25))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw RadioError.message("HFCC’s \(season) schedule is currently unavailable.")
        }
        defer { try? FileManager.default.removeItem(at: file) }
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard (1...4_000_000).contains(size) else {
            throw RadioError.message("The HFCC download has an unexpected size.")
        }
        let schedule = try parse(file: file, season: season, downloaded: now)
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(schedule).write(to: cache, options: .atomic)
        return schedule
    }

    static func parse(file: URL, season: String, downloaded: Date) throws -> Self {
        let archive = try FCCArchive(url: file)
        let names = try reference("broadcas.txt", in: archive)
        let languages = try reference("language.txt", in: archive)
        let sites = try reference("site.txt", in: archive, nameEnd: 34)
        let administrations = (try? reference("admin.txt", in: archive, nameEnd: 54)) ?? [:]
        var countries = [String: String]()
        var positions = [String: SpectrumLocation]()
        try archive.lines("site.txt") { bytes in
            guard bytes.count >= 38, bytes.first != 59 else { return }
            let site = String(decoding: bytes.prefix(3), as: UTF8.self)
            let code = String(decoding: bytes[35..<38], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            if !code.isEmpty { countries[site] = administrations[code] ?? code }
            guard bytes.count >= 51,
                  let lat = coordinate(String(decoding: bytes[39..<44], as: UTF8.self), latitude: true),
                  let lon = coordinate(String(decoding: bytes[45..<51], as: UTF8.self), latitude: false) else { return }
            positions[site] = SpectrumLocation(latitude: lat, longitude: lon)
        }
        var rows: [ShortwaveBroadcast] = []
        try archive.lines("\(season)all00.txt") { bytes in
            guard bytes.count >= 124, bytes.first != 59 else { return }
            func field(_ range: Range<Int>) -> String {
                String(decoding: bytes[range], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            }
            guard let kHz = UInt32(field(0..<5)), (2_000...30_000).contains(kHz),
                  let start = minutes(field(6..<10)), start < 1440,
                  let end = minutes(field(11..<15)), start != end,
                  let first = day(field(80..<86)), let last = day(field(87..<93)), first <= last
            else { return }
            let days = field(72..<79)
            guard !days.isEmpty, days.allSatisfy({ "1234567".contains($0) }) else { return }
            let code = field(117..<120)
            let site = field(47..<50)
            let target = field(16..<46)
            let language = Array(field(102..<112).filter(\.isLetter))
            let languageNames = stride(from: 0, to: language.count, by: 3).map { index in
                let code = String(language[index..<min(index + 3, language.count)])
                return languages[code.uppercased()] ?? code
            }
            rows.append(ShortwaveBroadcast(id: rows.count, frequency: kHz * 1_000, startMinute: start,
                                           endMinute: end, firstDay: first, lastDay: last, weekdays: days,
                                           broadcaster: names[code] ?? (code.isEmpty ? field(121..<124) : code),
                                           site: sites[site] ?? site, languages: languageNames, target: target,
                                           zones: zoneNumbers(target), modulation: field(94..<95),
                                           powerKW: Int(field(51..<55)), transmitter: positions[site], country: countries[site]))
        }
        guard !rows.isEmpty else { throw RadioError.message("The HFCC schedule contained no readable broadcasts.") }
        return Self(season: season, downloaded: downloaded, broadcasts: rows)
    }

    static func coordinate(_ text: String, latitude: Bool) -> Double? {
        guard text.count == (latitude ? 5 : 6), let degrees = Int(text.dropLast(3)),
              let minutes = Int(text.suffix(2)), (0..<60).contains(minutes),
              let direction = text.dropLast(2).last, (latitude ? "NS" : "EW").contains(direction)
        else { return nil }
        let value = Double(degrees) + Double(minutes) / 60
        guard value >= 0, value <= (latitude ? 90 : 180) else { return nil }
        return "SW".contains(direction) ? -value : value
    }

    private static func reference(_ member: String, in archive: FCCArchive, nameEnd: Int? = nil) throws -> [String: String] {
        var result: [String: String] = [:]
        try archive.lines(member) { bytes in
            guard bytes.count > 4, bytes.first != 59, bytes[3] == 32 else { return }
            let code = String(decoding: bytes.prefix(3), as: UTF8.self).uppercased()
            let value = bytes[4..<min(nameEnd ?? bytes.count, bytes.count)]
            let name = String(bytes: value, encoding: .utf8) ?? String(bytes: value, encoding: .isoLatin1) ?? ""
            result[code] = name.trimmingCharacters(in: .whitespaces)
        }
        return result
    }

    private static func minutes(_ value: String) -> Int? {
        guard value.count == 4, let number = Int(value), number >= 0,
              number <= 2400, number % 100 < 60 else { return nil }
        return number / 100 * 60 + number % 100
    }

    private static func day(_ value: String) -> Date? {
        guard value.count == 6, let day = Int(value.prefix(2)), let month = Int(value.dropFirst(2).prefix(2)),
              let year = Int(value.suffix(2)) else { return nil }
        let components = DateComponents(year: 2000 + year, month: month, day: day)
        guard let date = utc.date(from: components), utc.component(.day, from: date) == day else { return nil }
        return date
    }

    private static func zoneNumbers(_ target: String) -> [Int] {
        var zones = Set<Int>()
        for item in target.split(separator: ",") {
            let bounds = item.split(separator: "-").compactMap { Int($0.prefix(while: \.isNumber)) }
            guard let first = bounds.first, let last = bounds.last, (1...85).contains(first),
                  (first...85).contains(last) else { continue }
            zones.formUnion(first...last)
        }
        return zones.sorted()
    }
}
