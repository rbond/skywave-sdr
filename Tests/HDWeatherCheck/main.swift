import Foundation
import CoreGraphics
import ImageIO

func testPNG(alpha: [UInt8]?) -> Data {
    let width=2, height=2
    var pixels=[UInt8]()
    for index in 0..<(width * height) {
        pixels.append(contentsOf:[40,120,200])
        if let alpha { pixels.append(alpha[index]) }
    }
    let provider=CGDataProvider(data:Data(pixels) as CFData)!
    let image=CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:alpha == nil ? 24:32,
                      bytesPerRow:width * (alpha == nil ? 3:4),space:CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo:CGBitmapInfo(rawValue:(alpha == nil ? CGImageAlphaInfo.none:CGImageAlphaInfo.last).rawValue),
                      provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)!
    let output=NSMutableData()
    let destination=CGImageDestinationCreateWithData(output,"public.png" as CFString,1,nil)!
    CGImageDestinationAddImage(destination,image,nil)
    precondition(CGImageDestinationFinalize(destination),"Could not generate PNG fixture")
    return output as Data
}

let root=FileManager.default.currentDirectoryPath
let png=try Data(contentsOf:URL(fileURLWithPath:root+"/SkywaveSDR/Assets.xcassets/AppIcon.appiconset/icon_16x16@1x.png"))
let now=Date(),stamp=now.timeIntervalSince1970
var history=HDWeatherHistory()
func accept(_ timestamp:Double,_ data:Data=png,_ type:Int=13) {
    history.accept(type:type,sequence:1,timestamp:timestamp,north:45,west:-100,south:30,east:-80,name:"test.png",data:data,now:now)
}
accept(stamp); accept(stamp)
precondition(history.frames.count==1,"Repeated image duplicated")
precondition(!history.frames[0].stale(at:now),"New image marked stale")
precondition(history.frames[0].stale(at:now.addingTimeInterval(1201)),"Old image not marked stale")
accept(stamp-5,Data([1,2,3]));precondition(history.rejected==1 && history.frames.count==1,"Malformed image accepted")
accept(stamp-10,png,8);precondition(history.trafficImages==1 && history.frames.count==1,"Traffic mixed into weather")
precondition(history.trafficFrames.count==1 && history.trafficFrames[0].data==png,"Traffic image not retained")
for n in 1...20 { accept(stamp+Double(n)) }
precondition(history.frames.count==12 && history.frames.first!.broadcast < history.frames.last!.broadcast,"History bound/order wrong")
var coverageHistory=HDWeatherHistory()
let coverageCases:[(name:String,alpha:[UInt8]?,visible:Int,transparent:Bool)]=[
    ("fully transparent",[0,0,0,0],0,true),
    ("sparse including faint alpha",[0,1,128,255],3,true),
    ("partly translucent",[128,128,128,128],4,true),
    ("opaque RGBA",[255,255,255,255],4,false),
    ("opaque RGB",nil,4,false)
]
for (index,test) in coverageCases.enumerated() {
    let data=testPNG(alpha:test.alpha)
    coverageHistory.accept(type:13,sequence:index,timestamp:stamp+Double(index),north:45,west:-100,south:30,east:-80,
                           name:test.name,data:data,now:now)
    precondition(coverageHistory.frames.count==index+1,"PNG fixture rejected: \(test.name)")
    let frame=coverageHistory.frames[index]
    precondition(frame.pixelWidth==2 && frame.pixelHeight==2 && frame.pixelCount==4,"Incorrect pixel dimensions: \(test.name)")
    precondition(frame.visiblePixelCount==test.visible && frame.visiblePixelFraction==Double(test.visible)/4,"Incorrect visible alpha coverage: \(test.name)")
    precondition(frame.hasTransparency==test.transparent && frame.isFullyTransparent==(test.visible==0),"Incorrect transparency classification: \(test.name)")
    precondition(frame.data==data,"Coverage analysis changed broadcast bytes: \(test.name)")
}
let transparentFrame=coverageHistory.frames[0]
coverageHistory.accept(type:13,sequence:9,timestamp:stamp,north:45,west:-100,south:30,east:-80,
                       name:transparentFrame.name,data:testPNG(alpha:[255,255,255,255]),now:now)
precondition(coverageHistory.frames.count==coverageCases.count && coverageHistory.frames[0].id==transparentFrame.id && coverageHistory.frames[0].isFullyTransparent,
             "Duplicate image changed cached frame coverage")

var trafficHistory=HDWeatherHistory()
func acceptTraffic(_ timestamp:Double,west:Double = -100,data:Data=png,north:Double=45) {
    trafficHistory.accept(type:8,sequence:1,timestamp:timestamp,north:north,west:west,south:44,east:west+0.5,
                          name:"traffic.png",data:data,now:now)
}
acceptTraffic(stamp)
acceptTraffic(stamp,west:-99)
precondition(trafficHistory.trafficFrames.count==2,"Traffic tiles with the same timestamp were merged")
let firstTileID=trafficHistory.trafficFrames[0].id
acceptTraffic(stamp+2,data:testPNG(alpha:[0,1,128,255]))
precondition(trafficHistory.trafficFrames.count==2 && trafficHistory.trafficFrames.last!.id != firstTileID && trafficHistory.trafficFrames.last!.visiblePixelCount==3,
             "New traffic tile did not replace its prior bounds/coverage")
let latestTileID=trafficHistory.trafficFrames.last!.id
acceptTraffic(stamp-1)
acceptTraffic(stamp+2)
precondition(trafficHistory.trafficFrames.count==2 && trafficHistory.trafficFrames.last!.id==latestTileID,"Older or duplicate traffic replaced latest tile")
acceptTraffic(stamp+3,data:Data([1,2,3]))
acceptTraffic(.nan)
acceptTraffic(stamp+3,north:43)
precondition(trafficHistory.rejected==3 && trafficHistory.trafficFrames.count==2,"Invalid traffic images, timestamps or bounds accepted")
for index in 0..<70 { acceptTraffic(stamp+Double(index)+10,west:-170+Double(index)) }
precondition(trafficHistory.trafficFrames.count==64 && trafficHistory.trafficFrames.first!.broadcast.timeIntervalSince1970==stamp+16,
             "Traffic tile history was not bounded or did not evict the oldest tile")
precondition(trafficHistory.trafficImages==78 && trafficHistory.frames.isEmpty,"Traffic received counter or weather isolation changed")
let decoder=try HDDecoder(libraryPath:root+"/.build/libfakeweather.dylib")
var payload=Array(png)
try decoder.process(payload)
payload=[UInt8](repeating:0,count:payload.count)
let frames=decoder.info.weather.frames
precondition(frames.count==1 && frames[0].data==png,"Bridge did not copy borrowed image")
precondition(frames[0].name=="WeatherImage_test.png" && frames[0].north==45 && frames[0].west == -100,"Bridge metadata incorrect")
precondition(frames[0].broadcast.timeIntervalSince1970==1767268800,"UTC timestamp conversion failed")
print("PASS: valid/invalid images, duplicates, stale timestamps, traffic tile replacement/validation/isolation, bounded histories, transparent/sparse/opaque pixel coverage, C/Swift image payload copying, bounds and UTC timestamp")
