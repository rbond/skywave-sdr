import Foundation

struct HDInfo: Sendable {
    var weather = HDWeatherHistory()
    var synchronized = false
    var station = ""
    var title = ""
    var artist = ""
    var programs: [UInt32] = [0]
    var selected: UInt32 = 0
    var audioFrames = 0
    var damagedFrames = 0
    var lowerMER: Float?
    var upperMER: Float?
    var ber: Float?
    var playing = false
    var status: String {
        if playing { return "Playing HD\(selected+1)" }
        return synchronized ? "Digital lock · waiting for HD\(selected+1) audio" : "Searching for digital signal…"
    }
}
/// Called exclusively on the radio processing queue; nrsc5's pipe API is synchronous.
final class HDDecoder {
    private var handle: OpaquePointer?
    private(set) var info = HDInfo()
    var onAudio: (([Float]) -> Void)?
    var onDiscontinuity: (() -> Void)?
    init(libraryPath: String? = nil) throws {
        var error = [CChar](repeating:0,count:1024)
        let path = libraryPath ?? (Bundle.main.privateFrameworksPath ?? "") + "/libskywavehd.dylib"
        handle = skywave_hd_open(path, { opaque, kind, program, first, second, samples, count, value, other, flags in
            guard let opaque else { return }
            let decoder = Unmanaged<HDDecoder>.fromOpaque(opaque).takeUnretainedValue()
            decoder.receive(kind: kind, program: program, first: first, second: second, samples: samples, count: count, value: value, other: other, flags: flags)
        }, Unmanaged.passUnretained(self).toOpaque(), &error, UInt32(error.count))
        guard handle != nil else { throw RadioError.message("HD Radio unavailable: \(String(cString:error))") }
        skywave_hd_set_image_callback(handle) { opaque,event in
            guard let opaque,let event else { return }
            let decoder=Unmanaged<HDDecoder>.fromOpaque(opaque).takeUnretainedValue()
            let image=event.pointee
            guard let pointer=image.data,image.size>0,image.size<=8_000_000 else { return }
            decoder.info.weather.accept(type:Int(image.type),sequence:Int(image.sequence),timestamp:image.timestamp,north:Double(image.north),west:Double(image.west),south:Double(image.south),east:Double(image.east),name:image.name.map{String(cString:$0)} ?? "Weather image",data:Data(bytes:pointer,count:Int(image.size)))
        }
    }
    deinit { if let handle { skywave_hd_close(handle) } }
    func select(_ program: UInt32) {
        guard program != info.selected else { return }
        info.selected = program; info.title = ""; info.artist = ""; info.playing = false
        onDiscontinuity?()
    }
    func process(_ bytes: [UInt8]) throws {
        guard let handle else { return }
        let result = bytes.withUnsafeBufferPointer { skywave_hd_feed(handle,$0.baseAddress,UInt32($0.count)) }
        guard result == 0 else { throw RadioError.message("HD sample decoding failed (\(result))") }
    }
    private func receive(kind: Int32, program: UInt32, first: UnsafePointer<CChar>?, second: UnsafePointer<CChar>?, samples: UnsafePointer<Int16>?, count: UInt32, value: Float, other: Float, flags: UInt32) {
        switch kind {
        case 1: info.synchronized = true
        case 2:
            info.synchronized = false; info.playing = false
            onDiscontinuity?()
        case 3: info.lowerMER = value; info.upperMER = other
        case 4:
            if flags == 0 && program < 8 && !info.programs.contains(program) { info.programs.append(program); info.programs.sort() }
        case 5: info.station = first.map { String(cString:$0) } ?? ""
        case 6:
            if program == info.selected {
                info.title = first.map { String(cString:$0) } ?? ""
                info.artist = second.map { String(cString:$0) } ?? ""
            }
        case 7:
            guard program == info.selected else { return }
            guard flags == 0, let samples, count > 0, count % 2 == 0 else {
                if flags & 2 != 0 { info.damagedFrames += 1 }
                let wasPlaying = info.playing; info.playing = false
                if wasPlaying { onDiscontinuity?() }; return
            }
            info.audioFrames += 1; info.playing = true
            onAudio?((0..<Int(count)).map { Float(samples[$0])/32768 })
        case 8: info.ber = value
        default: break
        }
    }
}
