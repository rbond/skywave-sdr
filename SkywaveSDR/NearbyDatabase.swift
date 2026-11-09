import Foundation

struct NearbyFrequency: Identifiable, Sendable {
    let id: Int64
    let callsign: String
    let licensee: String
    let service: String
    let city: String
    let county: String
    let state: String
    let frequency: UInt32
    let emissions: String
    let stationClass: String
    let support: String
    let expires: String
    let updated: String
    let licenseID: String
    let miles: Double
    var canTryAnalog: Bool { support == "Analog FM licensed — unverified" }
    var receiverMode: ReceiverMode {
        ["16K","20K","25K"].contains(where:emissions.contains) ? .publicSafetyWideFM : .publicSafetyFM
    }
    var frequencyLabel: String { String(format:"%.5f",Double(frequency)/1_000_000) }
    var licenseURL: URL? {
        var parts=URLComponents(string:"https://wireless2.fcc.gov/UlsApp/UlsSearch/license.jsp")!
        parts.queryItems=[URLQueryItem(name:"licKey",value:licenseID)]
        return parts.url
    }
}
struct NearbySearch: Sendable {
    let rows: [NearbyFrequency]
    let total: Int
    let published: String
}

struct FCCIndexInfo: Sendable {
    let url: URL
    let publication: FCCIndexPublication
    let count: Int
    let etag: String?
    let lastModified: String?
}

enum NearbyDatabase {
    static let downloadedURL = URL.applicationSupportDirectory
        .appendingPathComponent("Skywave SDR/FCC/FCCNearby.sqlite")
    static func info(at url: URL) -> FCCIndexInfo? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var connection: OpaquePointer?
        let opened = sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY, nil)
        guard let connection else { return nil }
        defer { sqlite3_close(connection) }
        guard opened == SQLITE_OK else { return nil }
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(connection, "SELECT key,value FROM metadata", -1, &query, nil) == SQLITE_OK,
              let query else { return nil }
        defer { sqlite3_finalize(query) }
        var values: [String: String] = [:]
        var code = sqlite3_step(query)
        while code == SQLITE_ROW {
            if let key = sqlite3_column_text(query, 0), let value = sqlite3_column_text(query, 1) {
                values[String(cString: key)] = String(cString: value)
            }
            code = sqlite3_step(query)
        }
        guard code == SQLITE_DONE, values["schema"] == "1",
              let count = values["count"].flatMap({ Int($0) }), count > 0,
              let publication = values["published"].flatMap(FCCIndexPublication.init) else { return nil }
        return FCCIndexInfo(url: url, publication: publication, count: count,
                            etag: values["etag"], lastModified: values["last_modified"])
    }

    static func distance(lat1:Double,lon1:Double,lat2:Double,lon2:Double)->Double {
        let rad=Double.pi/180
        let a=pow(sin((lat2-lat1)*rad/2),2)+cos(lat1*rad)*cos(lat2*rad)*pow(sin((lon2-lon1)*rad/2),2)
        return 3958.7613*2*atan2(sqrt(max(0,a)),sqrt(max(0,1-a)))
    }
    static func query(location:RadioLocation,radius:Double,analogOnly:Bool,path:String?=nil) throws -> NearbySearch {
        guard location.latitude.isFinite,location.longitude.isFinite,abs(location.latitude)<=90,abs(location.longitude)<=180,radius>0,radius<=150 else { throw RadioError.message("Invalid search location or radius") }
        if let path { return try query(location: location, radius: radius, analogOnly: analogOnly, filename: path) }
        guard info(at: downloadedURL) != nil else {
            throw RadioError.message("Download the FCC database in Nearby to search licensed frequencies.")
        }
        return try query(location: location, radius: radius, analogOnly: analogOnly, filename: downloadedURL.path)
    }

    private static func query(location: RadioLocation, radius: Double, analogOnly: Bool, filename: String) throws -> NearbySearch {
        var db:OpaquePointer?
        guard sqlite3_open_v2(filename,&db,SQLITE_OPEN_READONLY,nil)==SQLITE_OK,let db else {
            if let db { sqlite3_close(db) }
            throw RadioError.message("Cannot open the FCC database.")
        }
        defer { sqlite3_close(db) }
        var stmt:OpaquePointer?
        let sql="SELECT * FROM candidates WHERE latitude BETWEEN ? AND ?"+(analogOnly ? " AND support='Analog FM licensed — unverified'":"")
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil)==SQLITE_OK,let stmt else { throw RadioError.message("FCC index is incompatible") }
        defer { sqlite3_finalize(stmt) }
        let latitudeRange=radius/68
        sqlite3_bind_double(stmt,1,location.latitude-latitudeRange); sqlite3_bind_double(stmt,2,location.latitude+latitudeRange)
        func text(_ i:Int32)->String { sqlite3_column_text(stmt,i).map { String(cString:$0) } ?? "" }
        var results:[NearbyFrequency]=[]
        var code=sqlite3_step(stmt)
        while code==SQLITE_ROW {
            let miles=distance(lat1:location.latitude,lon1:location.longitude,lat2:sqlite3_column_double(stmt,7),lon2:sqlite3_column_double(stmt,8))
            if miles<=radius, let frequency = UInt32(exactly: sqlite3_column_int64(stmt, 9)) {
                results.append(NearbyFrequency(id:sqlite3_column_int64(stmt,0),callsign:text(1),licensee:text(2),service:text(3),city:text(4),county:text(5),state:text(6),frequency:frequency,emissions:text(10),stationClass:text(11),support:text(12),expires:text(13),updated:text(14),licenseID:text(15),miles:miles))
            }
            code=sqlite3_step(stmt)
        }
        guard code==SQLITE_DONE else { throw RadioError.message("FCC database search failed") }
        results.sort { $0.miles==$1.miles ? $0.frequency<$1.frequency : $0.miles<$1.miles }
        var meta:OpaquePointer?,published="FCC ULS"
        if sqlite3_prepare_v2(db,"SELECT value FROM metadata WHERE key='published'",-1,&meta,nil)==SQLITE_OK,let meta {
            if sqlite3_step(meta)==SQLITE_ROW,let value=sqlite3_column_text(meta,0) { published=String(cString:value) }
            sqlite3_finalize(meta)
        }
        return NearbySearch(rows:Array(results.prefix(500)),total:results.count,published:published)
    }
}
