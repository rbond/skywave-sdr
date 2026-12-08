import Foundation

/// A reported APRS symbol, independent of the input that delivered its position.
/// A valid but unassigned table slot is retained rather than guessed from status.
struct APRSSymbol: Hashable, Identifiable, Sendable {
    enum Table: String, CaseIterable, Identifiable, Sendable {
        case primary = "/", alternate = "\\"
        var id: Self { self }
        var label: String { self == .primary ? "Primary /" : "Alternate \\" }
    }

    let rawValue: String
    var id: String { rawValue }

    init?(rawValue: String) {
        let bytes = Array(rawValue.utf8)
        guard bytes.count == 2, (33...126).contains(bytes[1]),
              bytes[0] == 47 || bytes[0] == 92 || (48...57).contains(bytes[0]) || (65...90).contains(bytes[0]) else { return nil }
        self.rawValue = rawValue
    }

    var table: Table { rawValue.first == "/" ? .primary : .alternate }
    var character: String { String(rawValue.suffix(1)) }
    var overlay: String? {
        let value = String(rawValue.prefix(1))
        return value == "/" || value == "\\" ? nil : value
    }
    var baseCode: String { table.rawValue + character }
    var spriteIndex: Int { Int(rawValue.utf8.last!) - 33 }
    var spriteColumn: Int { spriteIndex % 16 }
    var spriteRow: Int { spriteIndex / 16 }

    var name: String { APRSSymbolCatalog.names[baseCode] ?? "Reserved / unassigned" }
    var accessibilityDescription: String {
        let tableName = table == .primary ? "primary table" : "alternate table"
        return "\(name), \(rawValue), \(tableName)" + (overlay.map { ", overlay \($0)" } ?? "")
    }

    static func symbols(in table: Table) -> [Self] {
        (33...126).compactMap { Self(rawValue: table.rawValue + String(UnicodeScalar($0)!)) }
    }
}

enum APRSSymbolCatalog {
    // This data is a format conversion of hessu/aprs-symbol-index, CC BY-SA 4.0.
    // The separately bundled JSON includes source, revision and licence metadata.
    static let names: [String: String] = {
        guard let url = Bundle.main.url(forResource: "APRSSymbolNames", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let index = try? JSONDecoder().decode(Index.self, from: data) else { return [:] }
        return index.symbols
    }()

    static var credits: String {
        guard let url = Bundle.main.url(forResource: "APRSSymbols-CREDITS", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return "APRS symbol artwork: Heikki Hannikainen OH7LZB and contributors. Mixed per-symbol licensing; see github.com/hessu/aprs-symbols/COPYRIGHT.md. Symbol descriptions: hessu/aprs-symbol-index, CC BY-SA 4.0."
        }
        return text
    }

    private struct Index: Decodable { let symbols: [String: String] }
}
