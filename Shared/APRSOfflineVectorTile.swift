import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import zlib

/// A small, bounded OpenMapTiles reader and street-map renderer. Downloaded
/// protobuf is untrusted; neither decoding nor rendering performs any I/O.
enum APRSOfflineVectorTile {
    static let maximumEncodedBytes = 2 * 1_024 * 1_024
    static let maximumDecodedBytes = 16 * 1_024 * 1_024

    enum Failure: LocalizedError {
        case invalid(String)
        var errorDescription: String? {
            switch self { case .invalid(let reason): "Invalid offline map tile: \(reason)" }
        }
    }

    static func validate(_ data: Data) throws { _ = try decode(data) }

    /// Render a 256-point tile at 2×. Higher map zooms crop a downloaded parent
    /// tile. Text is placed in output pixels, rather than being enlarged with
    /// the geometry; all drawing remains clipped to this tile.
    static func render(_ data: Data, tileZoom: Int, displayZoom: Int? = nil,
                       childX: Int = 0, childY: Int = 0) throws -> Data {
        let displayZoom = displayZoom ?? tileZoom
        guard (0...24).contains(tileZoom), (tileZoom...24).contains(displayZoom),
              displayZoom - tileZoom <= 12 else { throw Failure.invalid("unsupported zoom") }
        let factor = 1 << (displayZoom - tileZoom)
        guard (0..<factor).contains(childX), (0..<factor).contains(childY) else {
            throw Failure.invalid("invalid parent-tile crop")
        }
        let layers = try decode(data)
        guard let context = CGContext(data: nil, width: 512, height: 512, bitsPerComponent: 8,
            bytesPerRow: 512 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
            throw Failure.invalid("could not create map image")
        }
        context.translateBy(x: 0, y: 512); context.scaleBy(x: 1, y: -1)
        context.setFillColor(color(0.95, 0.95, 0.91)); context.fill(CGRect(x: 0, y: 0, width: 512, height: 512))
        context.setLineJoin(.round); context.setLineCap(.round)
        let order = ["landcover", "landuse", "water", "building", "boundary", "waterway", "transportation"]
        for name in order {
            for layer in layers where layer.name == name {
                for feature in layer.features {
                    let path = geometry(feature, extent: layer.extent, factor: factor, childX: childX, childY: childY)
                    let kind = feature.properties["class"]?.string ?? ""
                    switch name {
                    case "landcover", "landuse":
                        guard feature.type == 3 else { continue }
                        let green = ["wood", "forest", "grass", "park", "recreation_ground", "cemetery", "pitch"].contains(kind)
                        context.setFillColor(green ? color(0.81, 0.88, 0.76) : color(0.90, 0.90, 0.86))
                        context.addPath(path); context.fillPath(using: .evenOdd)
                    case "water":
                        guard feature.type == 3 else { continue }
                        context.setFillColor(color(0.62, 0.79, 0.88)); context.addPath(path); context.fillPath(using: .evenOdd)
                    case "building":
                        guard feature.type == 3, displayZoom >= 13 else { continue }
                        context.setFillColor(color(0.82, 0.81, 0.78)); context.addPath(path); context.fillPath(using: .evenOdd)
                    case "boundary":
                        guard feature.type == 2 else { continue }
                        context.setStrokeColor(color(0.61, 0.62, 0.60)); context.setLineWidth(1.3)
                        context.setLineDash(phase: 0, lengths: [5, 4]); context.addPath(path); context.strokePath()
                        context.setLineDash(phase: 0, lengths: [])
                    case "waterway":
                        guard feature.type == 2 else { continue }
                        context.setStrokeColor(color(0.49, 0.71, 0.83)); context.setLineWidth(kind == "river" ? 3 : 1.5)
                        context.addPath(path); context.strokePath()
                    case "transportation":
                        guard feature.type == 2 else { continue }
                        let major = ["motorway", "trunk", "primary"].contains(kind)
                        let secondary = ["secondary", "tertiary"].contains(kind)
                        let width: CGFloat = major ? 6 : secondary ? 4 : kind == "path" ? 1.5 : 2.5
                        if kind == "rail" || kind == "transit" {
                            context.setStrokeColor(color(0.62, 0.62, 0.59)); context.setLineWidth(1.5)
                            context.setLineDash(phase: 0, lengths: [6, 4]); context.addPath(path); context.strokePath()
                            context.setLineDash(phase: 0, lengths: [])
                        } else {
                            context.setStrokeColor(color(0.77, 0.77, 0.73)); context.setLineWidth(width + 1.5)
                            context.addPath(path); context.strokePath()
                            context.setStrokeColor(major ? color(0.98, 0.84, 0.54) : color(1, 1, 0.99))
                            context.setLineWidth(width); context.addPath(path); context.strokePath()
                        }
                    default: break
                    }
                }
            }
        }
        var candidates: [Label] = []
        for layer in layers where ["place", "transportation_name", "water_name"].contains(layer.name) {
            for feature in layer.features {
                guard let text = labelText(feature), !text.isEmpty,
                      let anchor = labelAnchor(feature, extent: layer.extent, factor: factor, childX: childX, childY: childY) else { continue }
                let place = layer.name == "place"
                let kind = feature.properties["class"]?.string ?? ""
                let fontSize: CGFloat = place ? (["city", "country", "state"].contains(kind) ? 27 : 23) : 20
                candidates.append(Label(text: text, anchor: anchor, size: fontSize,
                    priority: place ? feature.properties["rank"]?.number ?? 10 : 100))
            }
        }
        var occupied: [CGRect] = []
        let canvas = CGRect(x: 5, y: 5, width: 502, height: 502)
        for candidate in candidates.sorted(by: { $0.priority < $1.priority }) {
            guard occupied.count < 96 else { break }
            let font = CTFontCreateUIFontForLanguage(.system, candidate.size, nil)
                ?? CTFontCreateWithName("Helvetica" as CFString, candidate.size, nil)
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color(0.23, 0.27, 0.27)
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: candidate.text, attributes: attributes))
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
            guard width > 0, width.isFinite else { continue }
            let rect = CGRect(x: candidate.anchor.x - width / 2 - 3,
                y: candidate.anchor.y - (ascent + descent) / 2 - 3, width: width + 6, height: ascent + descent + 6)
            guard canvas.contains(rect), !occupied.contains(where: { $0.intersects(rect) }) else { continue }
            occupied.append(rect)
            context.saveGState(); context.translateBy(x: candidate.anchor.x, y: candidate.anchor.y); context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            let baseline = CGPoint(x: -width / 2, y: (descent - ascent) / 2)
            context.textPosition = baseline; context.setTextDrawingMode(.stroke)
            context.setStrokeColor(color(1, 1, 1)); context.setLineWidth(3); CTLineDraw(line, context)
            context.textPosition = baseline; context.setTextDrawingMode(.fill); CTLineDraw(line, context)
            context.restoreGState()
        }
        guard let image = context.makeImage() else { throw Failure.invalid("could not finish map image") }
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure.invalid("could not encode map image")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure.invalid("could not encode map image") }
        return png as Data
    }

    private struct Point { let x: Int; let y: Int }
    private struct Path { var points: [Point]; var closed: Bool = false }
    private struct Feature { let type: Int; let paths: [Path]; let properties: [String: Value] }
    private struct Layer { let name: String; let extent: Int; let features: [Feature] }
    private struct Label { let text: String; let anchor: CGPoint; let size: CGFloat; let priority: Double }
    private enum Value {
        case text(String), numeric(Double), flag(Bool), none
        var string: String? { if case .text(let value) = self { value } else { nil } }
        var number: Double? { if case .numeric(let value) = self { value } else { nil } }
    }
    private struct Budget { var features = 0; var points = 0 }
    private final class FieldBudget { var remaining = 250_000 }
    private static let wantedKeys: Set<String> = ["class", "subclass", "name", "name:en", "name:latin", "ref", "rank", "admin_level", "brunnel"]

    private static func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: 1)
    }

    private static func projected(_ point: Point, extent: Int, factor: Int, childX: Int, childY: Int) -> CGPoint {
        let scale = 512 * Double(factor) / Double(extent)
        return CGPoint(x: Double(point.x) * scale - Double(childX) * 512,
                       y: Double(point.y) * scale - Double(childY) * 512)
    }

    private static func geometry(_ feature: Feature, extent: Int, factor: Int, childX: Int, childY: Int) -> CGPath {
        let result = CGMutablePath()
        for path in feature.paths {
            guard let first = path.points.first else { continue }
            result.move(to: projected(first, extent: extent, factor: factor, childX: childX, childY: childY))
            for point in path.points.dropFirst() {
                result.addLine(to: projected(point, extent: extent, factor: factor, childX: childX, childY: childY))
            }
            if path.closed { result.closeSubpath() }
        }
        return result
    }

    private static func labelText(_ feature: Feature) -> String? {
        let text = ["name:en", "name:latin", "name", "ref"].compactMap { feature.properties[$0]?.string }.first
        guard let text else { return nil }
        return String(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(80))
    }

    private static func labelAnchor(_ feature: Feature, extent: Int, factor: Int, childX: Int, childY: Int) -> CGPoint? {
        let bounds = CGRect(x: 10, y: 10, width: 492, height: 492)
        if feature.type == 1 {
            return feature.paths.flatMap(\.points).map { projected($0, extent: extent, factor: factor, childX: childX, childY: childY) }.first { bounds.contains($0) }
        }
        var best: (Double, CGPoint)?
        for path in feature.paths {
            for (a, b) in zip(path.points, path.points.dropFirst()) {
                let a = projected(a, extent: extent, factor: factor, childX: childX, childY: childY)
                let b = projected(b, extent: extent, factor: factor, childX: childX, childY: childY)
                let midpoint = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                let length = hypot(b.x - a.x, b.y - a.y)
                if bounds.contains(midpoint), length > best?.0 ?? 0 { best = (length, midpoint) }
            }
        }
        return best?.1
    }

    private static func decodedBytes(_ data: Data) throws -> [UInt8] {
        guard data.count <= maximumEncodedBytes else { throw Failure.invalid("encoded data exceeds 2 MB") }
        guard data.starts(with: [0x1f, 0x8b]) else { return Array(data) }
        var stream = z_stream()
        guard inflateInit2_(&stream, MAX_WBITS + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw Failure.invalid("gzip setup failed")
        }
        defer { inflateEnd(&stream) }
        var output: [UInt8] = []; var chunk = [UInt8](repeating: 0, count: 65_536)
        try data.withUnsafeBytes { input in
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
            stream.avail_in = uInt(input.count)
            while true {
                let status = chunk.withUnsafeMutableBufferPointer { buffer -> Int32 in
                    stream.next_out = buffer.baseAddress; stream.avail_out = uInt(buffer.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let count = chunk.count - Int(stream.avail_out)
                guard output.count + count <= maximumDecodedBytes else { throw Failure.invalid("decoded data exceeds 16 MB") }
                output.append(contentsOf: chunk.prefix(count))
                if status == Z_STREAM_END {
                    guard stream.avail_in == 0 else { throw Failure.invalid("trailing gzip data") }
                    break
                }
                guard status == Z_OK, count > 0 || stream.avail_in > 0 else { throw Failure.invalid("corrupt or incomplete gzip stream") }
            }
        }
        return output
    }

    /// PBF views share one byte buffer; length-delimited fields never allocate
    /// another potentially attacker-sized buffer before their bounds are checked.
    private struct Reader {
        let bytes: [UInt8]
        var offset: Int
        let end: Int
        let fieldBudget: FieldBudget
        var remaining: Bool { offset < end }
        init(_ bytes: [UInt8], _ range: Range<Int>? = nil, fieldBudget: FieldBudget = FieldBudget()) {
            self.bytes = bytes; offset = range?.lowerBound ?? 0; end = range?.upperBound ?? bytes.count
            self.fieldBudget = fieldBudget
        }
        mutating func varint() throws -> UInt64 {
            var value: UInt64 = 0
            for index in 0..<10 {
                guard offset < end else { throw Failure.invalid("truncated integer") }
                let byte = bytes[offset]; offset += 1
                guard index != 9 || byte <= 1 else { throw Failure.invalid("integer overflow") }
                value |= UInt64(byte & 127) << (index * 7)
                if byte & 128 == 0 { return value }
            }
            throw Failure.invalid("integer overflow")
        }
        mutating func field() throws -> (number: Int, wire: Int) {
            guard fieldBudget.remaining > 0 else { throw Failure.invalid("too many protobuf fields") }
            fieldBudget.remaining -= 1
            let key = try varint()
            guard key >> 3 > 0, key >> 3 <= 0x1fff_ffff else { throw Failure.invalid("invalid protobuf field") }
            return (Int(key >> 3), Int(key & 7))
        }
        mutating func length() throws -> Range<Int> {
            let count = try varint()
            guard count <= UInt64(end - offset) else { throw Failure.invalid("truncated message") }
            let range = offset..<(offset + Int(count)); offset = range.upperBound; return range
        }
        mutating func fixed(_ count: Int) throws -> UInt64 {
            guard count <= end - offset else { throw Failure.invalid("truncated fixed value") }
            var result: UInt64 = 0
            for i in 0..<count { result |= UInt64(bytes[offset + i]) << (i * 8) }
            offset += count; return result
        }
        mutating func skip(_ wire: Int) throws {
            switch wire {
            case 0: _ = try varint()
            case 1: _ = try fixed(8)
            case 2: _ = try length()
            case 5: _ = try fixed(4)
            default: throw Failure.invalid("unsupported protobuf wire type")
            }
        }
        func string(_ range: Range<Int>, maximum: Int = 1_024) throws -> String {
            guard range.count <= maximum, let value = String(bytes: bytes[range], encoding: .utf8) else {
                throw Failure.invalid("invalid text")
            }
            return value
        }
    }

    private static func decode(_ data: Data) throws -> [Layer] {
        let bytes = try decodedBytes(data)
        var reader = Reader(bytes), layers: [Layer] = [], budget = Budget()
        while reader.remaining {
            let field = try reader.field()
            if field.number == 3 && field.wire == 2 {
                guard layers.count < 64 else { throw Failure.invalid("too many layers") }
                layers.append(try layer(bytes, range: reader.length(), fieldBudget: reader.fieldBudget, budget: &budget))
            } else { try reader.skip(field.wire) }
        }
        guard bytes.isEmpty || !layers.isEmpty else { throw Failure.invalid("missing vector layers") }
        return layers
    }

    private static func layer(_ bytes: [UInt8], range: Range<Int>, fieldBudget: FieldBudget, budget: inout Budget) throws -> Layer {
        var reader = Reader(bytes, range, fieldBudget: fieldBudget), name: String?, extent = 4_096, version = 1
        var keys: [String] = [], values: [Value] = [], features: [Range<Int>] = []
        while reader.remaining {
            let field = try reader.field()
            switch (field.number, field.wire) {
            case (1, 2): name = try reader.string(reader.length(), maximum: 256)
            case (2, 2):
                guard budget.features < 30_000 else { throw Failure.invalid("too many features") }
                budget.features += 1; features.append(try reader.length())
            case (3, 2):
                guard keys.count < 2_048 else { throw Failure.invalid("too many property keys") }
                keys.append(try reader.string(reader.length(), maximum: 256))
            case (4, 2):
                // Multilingual place layers can have more than 30,000 values
                // with far fewer features. Every entry and its nested fields
                // still consume the shared tile-wide protobuf field budget.
                values.append(try value(bytes, range: reader.length(), fieldBudget: fieldBudget))
            case (5, 0):
                let supplied = try reader.varint()
                guard (1...16_384).contains(supplied) else { throw Failure.invalid("invalid coordinate extent") }
                extent = Int(supplied)
            case (15, 0):
                let supplied = try reader.varint()
                guard (1...2).contains(supplied) else { throw Failure.invalid("unsupported vector-tile version") }
                version = Int(supplied)
            default: try reader.skip(field.wire)
            }
        }
        guard let name, !name.isEmpty, version > 0 else { throw Failure.invalid("missing layer name") }
        return Layer(name: name, extent: extent, features: try features.map {
            try feature(bytes, range: $0, keys: keys, values: values, fieldBudget: fieldBudget, budget: &budget)
        })
    }

    private static func value(_ bytes: [UInt8], range: Range<Int>, fieldBudget: FieldBudget) throws -> Value {
        var reader = Reader(bytes, range, fieldBudget: fieldBudget), result = Value.none, found = false
        while reader.remaining {
            let field = try reader.field()
            let next: Value
            switch (field.number, field.wire) {
            case (1, 2): next = .text(try reader.string(reader.length()))
            case (2, 5): next = .numeric(Double(Float(bitPattern: UInt32(try reader.fixed(4)))))
            case (3, 1): next = .numeric(Double(bitPattern: try reader.fixed(8)))
            case (4, 0): next = .numeric(Double(Int64(bitPattern: try reader.varint())))
            case (5, 0): next = .numeric(Double(try reader.varint()))
            case (6, 0): let n = try reader.varint(); next = .numeric(Double(Int64(n >> 1) ^ -Int64(n & 1)))
            case (7, 0): next = .flag(try reader.varint() != 0)
            default: try reader.skip(field.wire); continue
            }
            guard !found else { throw Failure.invalid("ambiguous property value") }
            if let number = next.number, !number.isFinite { throw Failure.invalid("nonfinite property") }
            result = next; found = true
        }
        return result
    }

    private static func feature(_ bytes: [UInt8], range: Range<Int>, keys: [String], values: [Value], fieldBudget: FieldBudget, budget: inout Budget) throws -> Feature {
        var reader = Reader(bytes, range, fieldBudget: fieldBudget), tags: [UInt64] = [], geometry: [UInt64] = [], type = 0
        while reader.remaining {
            let field = try reader.field()
            switch (field.number, field.wire) {
            case (2, 2):
                var packed = Reader(bytes, try reader.length(), fieldBudget: fieldBudget)
                while packed.remaining {
                    guard tags.count < 1_024 else { throw Failure.invalid("too many feature tags") }
                    tags.append(try packed.varint())
                }
            case (3, 0):
                let supplied = try reader.varint()
                guard supplied <= 3 else { throw Failure.invalid("invalid geometry type") }
                type = Int(supplied)
            case (4, 2):
                var packed = Reader(bytes, try reader.length(), fieldBudget: fieldBudget)
                while packed.remaining {
                    guard geometry.count < 1_000_000 else { throw Failure.invalid("excessive feature geometry") }
                    let n = try packed.varint()
                    guard n <= UInt32.max else { throw Failure.invalid("oversized geometry integer") }
                    geometry.append(n)
                }
            default: try reader.skip(field.wire)
            }
        }
        guard tags.count % 2 == 0 else { throw Failure.invalid("unpaired feature tags") }
        var properties: [String: Value] = [:]
        for i in stride(from: 0, to: tags.count, by: 2) {
            guard tags[i] < keys.count, tags[i + 1] < values.count else { throw Failure.invalid("property index outside table") }
            let key = keys[Int(tags[i])]
            if wantedKeys.contains(key) { properties[key] = values[Int(tags[i + 1])] }
        }
        return Feature(type: type, paths: try paths(geometry, type: type, budget: &budget), properties: properties)
    }

    private static func paths(_ commands: [UInt64], type: Int, budget: inout Budget) throws -> [Path] {
        if type == 0 {
            guard commands.isEmpty else { throw Failure.invalid("unknown geometry with commands") }
            return []
        }
        var paths: [Path] = [], index = 0, x = 0, y = 0
        while index < commands.count {
            let word = commands[index]; index += 1
            let command = Int(word & 7), count = Int(word >> 3)
            guard count > 0 else { throw Failure.invalid("empty geometry command") }
            switch command {
            case 1, 2:
                guard count <= (commands.count - index) / 2, budget.points + count <= 500_000,
                      command != 2 || (type != 1 && !paths.isEmpty && !paths[paths.count - 1].closed),
                      command != 1 || type == 1 || count == 1 else { throw Failure.invalid("invalid or excessive geometry") }
                for _ in 0..<count {
                    let dx = commands[index], dy = commands[index + 1]; index += 2
                    x += Int(dx >> 1) ^ -Int(dx & 1); y += Int(dy >> 1) ^ -Int(dy & 1)
                    guard abs(x) <= 1_000_000, abs(y) <= 1_000_000 else { throw Failure.invalid("coordinate outside safe bounds") }
                    let point = Point(x: x, y: y)
                    if command == 1 && type != 1 { paths.append(Path(points: [point])) }
                    else if type == 1 {
                        if paths.isEmpty { paths.append(Path(points: [])) }
                        paths[0].points.append(point)
                    } else { paths[paths.count - 1].points.append(point) }
                }
                budget.points += count
            case 7:
                guard type == 3, count == 1, !paths.isEmpty,
                      paths[paths.count - 1].points.count >= 3, !paths[paths.count - 1].closed else {
                    throw Failure.invalid("invalid polygon closure")
                }
                paths[paths.count - 1].closed = true
            default: throw Failure.invalid("unknown geometry command")
            }
        }
        guard !paths.isEmpty,
              type != 2 || paths.allSatisfy({ $0.points.count >= 2 }),
              type != 3 || paths.allSatisfy(\.closed) else { throw Failure.invalid("incomplete geometry") }
        return paths
    }
}
