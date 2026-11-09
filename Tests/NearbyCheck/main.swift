import Foundation
let root=FileManager.default.currentDirectoryPath
let path=CommandLine.arguments.count>1 ? CommandLine.arguments[1] : root+"/Data/FCC/FCCNearby.sqlite"
let center=RadioLocation(latitude:33.749,longitude:-84.388,label:"Atlanta public test coordinate")
let start=Date()
let all=try NearbyDatabase.query(location:center,radius:25,analogOnly:false,path:path)
precondition(!all.rows.isEmpty && all.total>=all.rows.count,"No public safety candidates found")
precondition(all.rows.allSatisfy{$0.miles<=25 && $0.frequency>=25_000_000 && $0.frequency<=1_766_000_000},"Radius/tuner bounds failed")
precondition(zip(all.rows,all.rows.dropFirst()).allSatisfy{$0.miles<=$1.miles},"Results not sorted")
precondition(all.rows.contains{$0.support.contains("Trunked")},"Trunking classification missing")
let analog=try NearbyDatabase.query(location:center,radius:25,analogOnly:true,path:path)
precondition(!analog.rows.isEmpty && analog.rows.allSatisfy(\.canTryAnalog),"Analog-only filter wrong")
precondition(all.rows.filter{$0.support.contains("Trunked") || $0.support.contains("Digital")}.allSatisfy{!$0.canTryAnalog},"Unsupported digital mode enabled")
precondition(analog.rows.allSatisfy{!$0.licenseID.isEmpty && $0.licenseURL?.host=="wireless2.fcc.gov"},"License links invalid")
let ocean=try NearbyDatabase.query(location:.init(latitude:0,longitude:-140,label:"Public ocean test"),radius:10,analogOnly:false,path:path)
precondition(ocean.total==0,"Empty search yielded records")
precondition(abs(NearbyDatabase.distance(lat1:0,lon1:0,lat2:0,lon2:1)-69.093)<0.1,"Distance calculation incorrect")
do { _ = try NearbyDatabase.query(location:.init(latitude:999,longitude:0,label:"Invalid"),radius:25,analogOnly:false,path:path); fatalError("Invalid coordinates accepted") } catch {}
print("PASS: \(all.total) FCC candidates within 25 miles of Atlanta; \(analog.total) analog candidates; sorting/radius/support/links/empty/validation. \(Date().timeIntervalSince(start)) sec")
print("Source: \(all.published)")
