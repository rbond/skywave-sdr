import Foundation

@main struct BuildAviationAirportDirectory {
    static func main() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.count == 2, args[0] == "--download" {
            let snapshot = try await AviationAirportSnapshot.download()
            try snapshot.save(to: URL(fileURLWithPath: args[1]))
            print("Downloaded FAA \(snapshot.effectiveDate): \(snapshot.airports.count) open landing facilities")
            return
        }
        guard args.count == 4 else {
            print("Usage: aviation-airports <APT.zip> <FRQ.zip> <yyyy-MM-dd> <output.json>")
            return
        }
        let snapshot = try AviationAirportSnapshot.fromArchives(airports: URL(fileURLWithPath: args[0]),
            frequencies: URL(fileURLWithPath: args[1]), effectiveDate: args[2])
        try snapshot.save(to: URL(fileURLWithPath: args[3]))
        print("FAA \(snapshot.effectiveDate): \(snapshot.airports.count) open landing facilities; \(snapshot.airports.filter { !$0.broadcasts.isEmpty }.count) with weather channels")
    }
}
