import Foundation
import CoreGraphics
import ImageIO
import zlib

@main struct OfflineVectorCheck {
    static func varint(_ value: UInt64) -> [UInt8] {
        var value = value, output: [UInt8] = []
        repeat { let byte = UInt8(value & 127); value >>= 7; output.append(byte | (value > 0 ? 128 : 0)) } while value > 0
        return output
    }
    static func field(_ number: UInt64, _ bytes: [UInt8]) -> [UInt8] {
        varint(number << 3 | 2) + varint(UInt64(bytes.count)) + bytes
    }
    static func number(_ field: UInt64, _ value: UInt64) -> [UInt8] { varint(field << 3) + varint(value) }
    static func zig(_ n: Int) -> UInt64 { UInt64(bitPattern: Int64(n) << 1 ^ Int64(n >> 63)) }
    static func layer(_ name: String, geometry: [UInt64], type: UInt64,
                      kind: String = "primary", title: String? = nil, extent: UInt64 = 4_096,
                      tags: [UInt64] = [0, 0], extra: [UInt8] = []) -> [UInt8] {
        var values = field(4, field(1, Array(kind.utf8)))
        var keys = field(3, Array("class".utf8)), featureTags = tags
        if let title {
            keys += field(3, Array("name".utf8)); values += field(4, field(1, Array(title.utf8)))
            featureTags += [1, 1]
        }
        let feature = field(2, featureTags.flatMap(varint)) + number(3, type) + field(4, geometry.flatMap(varint))
        return field(3, field(1, Array(name.utf8)) + field(2, feature) + keys + values + number(5, extent) + number(15, 2) + extra)
    }
    static func dictionaryTile(valueCount: Int, taggedValue: Int, emptyValues: Bool = false) -> Data {
        let point: [UInt64] = [9, zig(3_000), zig(800)]
        let feature = field(2, [0, 0, 1, UInt64(taggedValue)].flatMap(varint))
            + number(3, 1) + field(4, point.flatMap(varint))
        var body = field(1, Array("place".utf8)) + field(2, feature)
            + field(3, Array("class".utf8)) + field(3, Array("name".utf8))
        for index in 0..<valueCount {
            let value = emptyValues ? [] : index == 0 ? field(1, Array("city".utf8))
                : index == valueCount - 1 ? field(1, Array("Dictionary label".utf8)) : number(5, UInt64(index))
            body += field(4, value)
        }
        return Data(field(3, body + number(15, 2)))
    }
    static func gzip(_ data: Data) throws -> Data {
        var stream = z_stream()
        guard deflateInit2_(&stream, Z_BEST_SPEED, Z_DEFLATED, MAX_WBITS + 16, 8, Z_DEFAULT_STRATEGY,
            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw CocoaError(.coderInvalidValue) }
        defer { deflateEnd(&stream) }
        var output = Data(); var chunk = [UInt8](repeating: 0, count: 65_536)
        try data.withUnsafeBytes { input in
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
            stream.avail_in = uInt(input.count)
            while true {
                let status = chunk.withUnsafeMutableBufferPointer { buffer -> Int32 in
                    stream.next_out = buffer.baseAddress; stream.avail_out = uInt(buffer.count)
                    return deflate(&stream, Z_FINISH)
                }
                output.append(contentsOf: chunk.prefix(chunk.count - Int(stream.avail_out)))
                if status == Z_STREAM_END { break }
                guard status == Z_OK else { throw CocoaError(.coderInvalidValue) }
            }
        }
        return output
    }
    static func pixels(_ png: Data) throws -> [UInt8] {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width == 512, image.height == 512 else {
            throw CocoaError(.coderInvalidValue)
        }
        var pixels = [UInt8](repeating: 0, count: 512 * 512 * 4)
        let okay = pixels.withUnsafeMutableBytes { memory -> Bool in
            guard let context = CGContext(data: memory.baseAddress, width: 512, height: 512, bitsPerComponent: 8,
                bytesPerRow: 512 * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 512, height: 512)); return true
        }
        guard okay else { throw CocoaError(.coderInvalidValue) }
        return pixels
    }
    static func main() throws {
        var count = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) {
            precondition(value(), message); count += 1
        }
        func rejects(_ data: Data, _ description: String) {
            do { try APRSOfflineVectorTile.validate(data); preconditionFailure("Accepted \(description)") }
            catch { count += 1 }
        }
        let rectangle: [UInt64] = [9, 0, 0, 26, zig(2_048), 0, 0, zig(2_048), zig(-2_048), 0, 15]
        let road: [UInt64] = [9, 0, zig(3_400), 10, zig(4_096), 0]
        let water = layer("water", geometry: rectangle, type: 3, kind: "lake")
        let street = layer("transportation", geometry: road, type: 2)
        let withoutLabels = Data(water + street)
        let tile = Data(water + street + layer("place", geometry: [9, zig(3_000), zig(800)], type: 1, kind: "city", title: "Test City"))
        try APRSOfflineVectorTile.validate(tile); count += 1
        let png = try APRSOfflineVectorTile.render(tile, tileZoom: 13)
        check(png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]), "Native tile output must be PNG")
        let raster = try pixels(png)
        func pixel(_ x: Int, _ y: Int, _ p: [UInt8]) -> [UInt8] { Array(p[(y * 512 + x) * 4..<(y * 512 + x) * 4 + 4]) }
        let lake = pixel(80, 80, raster), ground = pixel(450, 50, raster), highway = pixel(400, 425, raster)
        check(lake[2] > lake[0] + 30 && lake[2] > 180, "Water polygon must be blue at its reported coordinates")
        check(abs(Int(ground[0]) - Int(ground[2])) < 25 && ground[0] > 220, "Land must remain a light street-map background")
        check(highway[0] > 220 && highway[1] > 180 && highway[2] < 180, "Primary road geometry must be visibly styled")
        check(stride(from: 3, to: raster.count, by: 4).allSatisfy { raster[$0] == 255 }, "The complete image must be opaque")
        let noText = try pixels(APRSOfflineVectorTile.render(withoutLabels, tileZoom: 13))
        check(zip(raster, noText).filter { $0 != $1 }.count > 100, "Place names must produce real CoreText glyphs")
        let left = try pixels(APRSOfflineVectorTile.render(tile, tileZoom: 13, displayZoom: 14, childX: 0, childY: 0))
        let right = try pixels(APRSOfflineVectorTile.render(tile, tileZoom: 13, displayZoom: 14, childX: 1, childY: 0))
        check(pixel(256, 256, left)[2] > pixel(256, 256, left)[0] + 30, "Overzoom must crop the correct parent quadrant")
        check(pixel(256, 256, right)[0] > 220, "Neighboring overzoom quadrant must not repeat parent water")
        for (z, display, x, y) in [(-1, 13, 0, 0), (13, 12, 0, 0), (0, 24, 0, 0), (13, 14, 2, 0), (13, 14, 0, -1)] {
            do { _ = try APRSOfflineVectorTile.render(tile, tileZoom: z, displayZoom: display, childX: x, childY: y); preconditionFailure("Invalid crop accepted") }
            catch { count += 1 }
        }
        try APRSOfflineVectorTile.validate(Data()); count += 1
        let compressed = try gzip(tile)
        try APRSOfflineVectorTile.validate(compressed); count += 1
        let gzipRaster = try pixels(APRSOfflineVectorTile.render(compressed, tileZoom: 13))
        check(gzipRaster == raster, "Raw and gzip tiles must draw the same map")
        rejects(Data(compressed.dropLast(5)), "truncated gzip")
        var badCRC = compressed; badCRC[badCRC.count - 8] ^= 1
        rejects(badCRC, "corrupt gzip checksum")
        rejects(compressed + Data([1]), "trailing gzip junk")
        rejects(try gzip(Data(repeating: 0, count: APRSOfflineVectorTile.maximumDecodedBytes + 1)), "gzip bomb")
        rejects(Data(repeating: 0, count: APRSOfflineVectorTile.maximumEncodedBytes + 1), "oversized encoded tile")
        rejects(tile + Data(Array(repeating: number(100, 0), count: 250_001).flatMap { $0 }), "excessive aggregate protobuf fields")
        let largeDictionary = dictionaryTile(valueCount: 66_001, taggedValue: 66_000)
        try APRSOfflineVectorTile.validate(largeDictionary); count += 1
        let expectedDictionary = Data(layer("place", geometry: [9, zig(3_000), zig(800)],
            type: 1, kind: "city", title: "Dictionary label"))
        let dictionaryRaster = try pixels(APRSOfflineVectorTile.render(largeDictionary, tileZoom: 2))
        let expectedDictionaryRaster = try pixels(APRSOfflineVectorTile.render(expectedDictionary, tileZoom: 2))
        check(dictionaryRaster == expectedDictionaryRaster, "Property indexes above 65,535 must retain the correct names and classes")
        rejects(dictionaryTile(valueCount: 66_001, taggedValue: 66_001), "out-of-range large property index")
        rejects(dictionaryTile(valueCount: 250_001, taggedValue: 0, emptyValues: true), "excessive empty dictionary values")
        rejects(dictionaryTile(valueCount: 125_001, taggedValue: 0), "excessive nested dictionary fields")
        let malformed: [(Data, String)] = [
            (Data([0]), "zero protobuf tag"), (Data([26, 255]), "truncated length"),
            (Data(repeating: 255, count: 11), "overflowing varint"), (Data([27]), "unsupported group wire"),
            (Data(layer("water", geometry: rectangle, type: 3, extent: 0)), "zero extent"),
            (Data(layer("water", geometry: rectangle, type: 3, extent: 16_385)), "excessive extent"),
            (Data(field(3, field(1, [255]))), "invalid UTF-8 layer"),
            (Data(layer("x", geometry: [9, 0, 0], type: 4)), "unknown geometry type"),
            (Data(layer("x", geometry: [11, 0, 0], type: 1)), "unknown geometry command"),
            (Data(layer("x", geometry: [9, 0], type: 1)), "missing coordinate"),
            (Data(layer("x", geometry: [9, zig(1_000_001), 0], type: 1)), "unsafe coordinate"),
            (Data(layer("x", geometry: [9, UInt64(UInt32.max) + 1, 0], type: 1)), "oversized geometry integer"),
            (Data(layer("x", geometry: [15], type: 3)), "closure without polygon"),
            (Data(layer("x", geometry: Array(rectangle.dropLast()), type: 3)), "unclosed polygon"),
            (Data(layer("x", geometry: [10, 0, 0], type: 2)), "line without initial MoveTo"),
            (Data(layer("x", geometry: [9, 0, 0, 10, 2, 2], type: 1)), "line command in point geometry"),
            (Data(layer("x", geometry: [9, 0, 0], type: 1, tags: [0])), "unpaired property tags"),
            (Data(layer("x", geometry: [9, 0, 0], type: 1, tags: [100, 0])), "out-of-range property key"),
            (Data(Array(repeating: field(3, field(1, Array("x".utf8))), count: 65).flatMap { $0 }), "too many layers"),
            (Data(field(3, field(1, Array("x".utf8)) + Array(repeating: field(2, []), count: 30_001).flatMap { $0 })), "too many features")
        ]
        for (data, description) in malformed { rejects(data, description) }
        try APRSOfflineVectorTile.validate(tile + Data(number(100, 123))); count += 1
        let output = URL(fileURLWithPath: ".build/aprs-offline-vector-check")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try png.write(to: output.appendingPathComponent("synthetic.png"))
        for (filename, zoom) in [("denver-9-106-194.pbf", 9), ("denver-13-1706-3108.pbf", 13),
                                 ("north-atlantic-2-1-1.pbf", 2)] {
            let data = try Data(contentsOf: URL(fileURLWithPath: "Tests/APRSOfflineVectorCheck/Fixtures/" + filename))
            try APRSOfflineVectorTile.validate(data); count += 1
            let png = try APRSOfflineVectorTile.render(data, tileZoom: zoom)
            let pixels = try pixels(png)
            check(png.count > 20_000, "Real maps must contain geographic detail rather than a blank tile")
            check(Set(pixels).count > 100, "Real road/water/label raster must contain varied native drawing")
            try png.write(to: output.appendingPathComponent(filename + ".png"))
            let compressed = try gzip(data)
            try APRSOfflineVectorTile.validate(compressed); count += 1
        }
        print("PASS: \(count) offline vector assertions: raw/gzip integrity, bounded protobuf/geometry, large property dictionaries, native opaque PNG, place labels, parent overzoom, and three real attributed OpenFreeMap tiles. No network or radio.")
    }
}
