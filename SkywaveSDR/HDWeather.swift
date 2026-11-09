import Foundation
import ImageIO

struct HDWeatherFrame: Identifiable, Sendable {
    let id=UUID()
    let broadcast: Date
    let received: Date
    let north: Double, west: Double, south: Double, east: Double
    let name: String
    let data: Data
    func stale(at now: Date) -> Bool { now.timeIntervalSince(broadcast)>20*60 || broadcast.timeIntervalSince(now)>300 }
}
struct HDWeatherHistory: Sendable {
    private(set) var frames:[HDWeatherFrame]=[]
    private(set) var trafficImages=0
    private(set) var rejected=0
    mutating func accept(type:Int,sequence:Int,timestamp:Double,north:Double,west:Double,south:Double,east:Double,name:String,data:Data,now:Date=Date()) {
        if type == 8 { trafficImages += 1; return }
        guard type == 13 else { return }
        guard timestamp.isFinite,timestamp>0,timestamp<now.timeIntervalSince1970+86400,
              [north,west,south,east].allSatisfy(\.isFinite),abs(north)<=90,abs(south)<=90,abs(west)<=180,abs(east)<=180,north>south,west != east,
              !data.isEmpty,data.count<=8_000_000,
              let image=CGImageSourceCreateWithData(data as CFData,nil),
              let properties=CGImageSourceCopyPropertiesAtIndex(image,0,nil) as? [CFString:Any],
              let width=properties[kCGImagePropertyPixelWidth] as? Int,
              let height=properties[kCGImagePropertyPixelHeight] as? Int,
              width>0,height>0,width<=4096,height<=4096,
              CGImageSourceCreateImageAtIndex(image,0,nil) != nil else { rejected += 1; return }
        let date=Date(timeIntervalSince1970:timestamp)
        guard !frames.contains(where:{$0.broadcast==date && $0.name==name && $0.north==north && $0.west==west && $0.south==south && $0.east==east}) else { return }
        frames.append(HDWeatherFrame(broadcast:date,received:now,north:north,west:west,south:south,east:east,name:name,data:data))
        frames.sort{$0.broadcast<$1.broadcast}
        if frames.count>12 { frames.removeFirst(frames.count-12) }
    }
}
