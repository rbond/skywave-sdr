import Foundation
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
for n in 1...20 { accept(stamp+Double(n)) }
precondition(history.frames.count==12 && history.frames.first!.broadcast < history.frames.last!.broadcast,"History bound/order wrong")
let decoder=try HDDecoder(libraryPath:root+"/.build/libfakeweather.dylib")
var payload=Array(png)
try decoder.process(payload)
payload=[UInt8](repeating:0,count:payload.count)
let frames=decoder.info.weather.frames
precondition(frames.count==1 && frames[0].data==png,"Bridge did not copy borrowed image")
precondition(frames[0].name=="WeatherImage_test.png" && frames[0].north==45 && frames[0].west == -100,"Bridge metadata incorrect")
precondition(frames[0].broadcast.timeIntervalSince1970==1767268800,"UTC timestamp conversion failed")
print("PASS: valid/invalid images, duplicates, stale timestamps, traffic isolation, bounded history, C/Swift image payload copying, bounds and UTC timestamp")
