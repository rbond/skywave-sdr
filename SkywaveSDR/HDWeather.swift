import Foundation
import ImageIO

struct HDWeatherFrame: Identifiable, Sendable {
    let id=UUID()
    let broadcast: Date
    let received: Date
    let north: Double, west: Double, south: Double, east: Double
    let name: String
    let data: Data
    let pixelWidth: Int
    let pixelHeight: Int
    /// Counts pixels with nonzero alpha, regardless of their color or meaning.
    let visiblePixelCount: Int
    let hasTransparency: Bool
    var pixelCount: Int { pixelWidth * pixelHeight }
    var visiblePixelFraction: Double { Double(visiblePixelCount) / Double(pixelCount) }
    var isFullyTransparent: Bool { visiblePixelCount == 0 }
    func stale(at now: Date) -> Bool { now.timeIntervalSince(broadcast)>20*60 || broadcast.timeIntervalSince(now)>300 }
}
struct HDWeatherHistory: Sendable {
    private(set) var frames:[HDWeatherFrame]=[]
    /// Latest validated broadcast image for each traffic tile's geographic bounds.
    private(set) var trafficFrames:[HDWeatherFrame]=[]
    private(set) var trafficImages=0
    private(set) var rejected=0
    mutating func accept(type:Int,sequence:Int,timestamp:Double,north:Double,west:Double,south:Double,east:Double,name:String,data:Data,now:Date=Date()) {
        if type == 8 { trafficImages += 1 }
        guard type == 13 || type == 8 else { return }
        guard timestamp.isFinite,timestamp>0,timestamp<now.timeIntervalSince1970+86400,
              [north,west,south,east].allSatisfy(\.isFinite),abs(north)<=90,abs(south)<=90,abs(west)<=180,abs(east)<=180,north>south,west != east,
              !data.isEmpty,data.count<=8_000_000,
              let image=CGImageSourceCreateWithData(data as CFData,nil),
              let properties=CGImageSourceCopyPropertiesAtIndex(image,0,nil) as? [CFString:Any],
              let width=properties[kCGImagePropertyPixelWidth] as? Int,
              let height=properties[kCGImagePropertyPixelHeight] as? Int,
              width>0,height>0,width<=4096,height<=4096,
              let decodedImage=CGImageSourceCreateImageAtIndex(image,0,nil) else { rejected += 1; return }
        let date=Date(timeIntervalSince1970:timestamp)
        let matchesBounds: (HDWeatherFrame) -> Bool = { $0.north==north && $0.west==west && $0.south==south && $0.east==east }
        let trafficIndex=type == 8 ? trafficFrames.firstIndex(where:matchesBounds):nil
        if type == 8 {
            if let trafficIndex,trafficFrames[trafficIndex].broadcast>=date { return }
        } else {
            guard !frames.contains(where:{$0.broadcast==date && $0.name==name && matchesBounds($0)}) else { return }
        }
        guard let coverage=Self.pixelCoverage(of:decodedImage) else { rejected += 1; return }
        let frame=HDWeatherFrame(broadcast:date,received:now,north:north,west:west,south:south,east:east,name:name,data:data,
                                 pixelWidth:width,pixelHeight:height,visiblePixelCount:coverage.visible,hasTransparency:coverage.hasTransparency)
        if type == 8 {
            if let trafficIndex { trafficFrames[trafficIndex]=frame }
            else { trafficFrames.append(frame) }
            trafficFrames.sort{$0.broadcast<$1.broadcast}
            if trafficFrames.count>64 { trafficFrames.removeFirst(trafficFrames.count-64) }
        } else {
            frames.append(frame)
            frames.sort{$0.broadcast<$1.broadcast}
            if frames.count>12 { frames.removeFirst(frames.count-12) }
        }
    }

    /// Normalize alpha once per unique received frame; the UI only reads the cached result.
    private static func pixelCoverage(of image: CGImage) -> (visible: Int, hasTransparency: Bool)? {
        let count=image.width * image.height
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return (count,false)
        default:
            break
        }
        var pixels=[UInt8](repeating:0,count:count * 4)
        return pixels.withUnsafeMutableBytes { storage in
            guard let context=CGContext(data:storage.baseAddress,width:image.width,height:image.height,
                                        bitsPerComponent:8,bytesPerRow:image.width * 4,
                                        space:CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
            context.setBlendMode(.copy)
            context.interpolationQuality = .none
            context.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
            let bytes=storage.bindMemory(to:UInt8.self)
            var visible=0, hasTransparency=false
            for offset in stride(from:3,to:bytes.count,by:4) {
                let alpha=bytes[offset]
                if alpha>0 { visible += 1 }
                if alpha<255 { hasTransparency=true }
            }
            return (visible,hasTransparency)
        }
    }
}
