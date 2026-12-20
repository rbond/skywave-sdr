import AppKit
import MapKit
import SwiftUI

@main @MainActor
struct TVDisplaysCheck {
    private static var count = 0

    private static func check(_ condition: Bool, _ message: String) {
        guard condition else { fatalError("Failed: \(message)") }
        count += 1
    }

    static func main() async throws {
        try await checkTracker()
        try checkGlobe()
        try checkPicker()
        checkCamera()
        try checkAircraft()
        try checkSpectrum()
        print("Skywave TV displays passed \(count) checks. Mac renders are in .build/tv/displays.")
    }

    private static func render(_ view: some View, name: String, width: Int, height: Int) throws {
        let content = view.frame(width: CGFloat(width), height: CGFloat(height))
            .environment(\.colorScheme, .dark).background(Color.tvInk)
        let renderer = ImageRenderer(content: content)
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { fatalError("Failed to render \(name)") }
        check(image.width == width && image.height == height, "\(name) render dimensions")
        try png.write(to: URL(fileURLWithPath: ".build/tv/displays/\(name).png"))
    }

    private static func checkPicker() throws {
        check(TVChoicePage(count: 0, size: 5, requested: 3).range.isEmpty, "empty picker")
        check(TVChoicePage(count: 6, size: 5, requested: 4).range == 5..<6, "shrink clamps to last page")
        check(TVChoicePage(count: 10, size: 5, requested: 1).range == 5..<10, "last full page")
        for size in [3, 4, 5] {
            let rows = (0...TVChoicePage(count: 201, size: size, requested: 0).last).flatMap {
                TVChoicePage(count: 201, size: size, requested: $0).range
            }
            check(rows == Array(0..<201), "every row is reachable once at page size \(size)")
        }
        let options = [TVChoice(id: "auto", title: "Auto", detail: "Choose a free SDR"),
                       TVChoice(id: "one", title: "Receiver one", detail: "Available on 20 m"),
                       TVChoice(id: "busy", title: "Receiver two", detail: "In use", enabled: false)]
        let picker = TVPickerScreen(title: "Choose an SDR", options: options, selectedID: "one", choose: { _ in }, close: {})
        try render(picker, name: "picker", width: 1920, height: 1080)
        // Inspect the label area of each row. A title and a Done button alone
        // can pass a size check even when all the choices are missing.
        let url = URL(fileURLWithPath: ".build/tv/displays/picker.png")
        guard let image = NSBitmapImageRep(data: try Data(contentsOf: url)) else { fatalError("Missing picker") }
        for (row, option) in options.enumerated() {
            var bright = 0, mint = 0
            for y in stride(from: 185 + row * 104, to: 275 + row * 104, by: 2) {
                for x in stride(from: 256, to: 815, by: 2) {
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if color.greenComponent > 0.58 {
                        bright += 1
                        if color.redComponent < 0.5 { mint += 1 }
                    }
                }
            }
            check(bright > 75, "visible row for \(option.id)")
            check((mint > 50) == (option.id == "one"), "selected row color for \(option.id)")
        }
    }

    private static func checkTracker() async throws {
        // Vallado's SGP4 verification satellite 00005. Fixed epoch avoids a
        // dependency on a live catalog, the wall clock, or a real observing site.
        let elements = SatelliteElements(
            line1: "1 00005U 58002B   00179.78495062  .00000023  00000-0  28098-4 0  4753",
            line2: "2 00005  34.2682 348.7242 1859667 331.7664  19.3264 10.82419157413667")
        let now = elements.epoch!
        let record = SatelliteRecord(id: 5, name: "VANGUARD 1", category: "Amateur", elements: elements,
                                     downlinks: [], source: "Test", fetchedAt: now)
        let site = SatelliteObserver(name: "Home", latitude: 37.5, longitude: -77.5, timeZoneIdentifier: "America/New_York")
        let target = TVSatelliteTarget(record: record, site: site)
        let forecast = try await target.forecast(at: now)
        check(forecast.track.count == 181, "90-minute ground track at 30-second intervals")
        check(forecast.passes.count >= 3, "upcoming passes")
        check(forecast.passes.allSatisfy { $0.maximumElevation >= 10 && $0.end <= forecast.end }, "pass thresholds")
        let withoutSite = try await TVSatelliteTarget(record: record, site: nil).forecast(at: now)
        check(withoutSite.passes.isEmpty, "no local passes without a site")
        check(withoutSite.track.map(\.longitude) == forecast.track.map(\.longitude), "site-independent ground track")
        let expiring = try await target.forecast(at: now.addingTimeInterval(30 * 86_400 - 45))
        check(expiring.track.count == 62, "track stops before element validity limit")
        do {
            _ = try await target.forecast(at: now.addingTimeInterval(30 * 86_400 + 1))
            fatalError("Accepted stale elements")
        } catch SatellitePlannerError.invalid {
            check(true, "expired elements rejected")
        }
        check(TVSatelliteForecast.countdown(-1) == "00:00:00", "countdown clamps at zero")
        check(TVSatelliteForecast.countdown(3599.01) == "01:00:00", "countdown rounds up across hour boundary")
        check(TVSatelliteMap.outlines.count == 128, "offline Natural Earth rings")
        let first = forecast.passes[0]
        let midflight = try await target.forecast(at: first.peak.addingTimeInterval(30))
        check(midflight.passes.first!.start < first.peak, "active pass acquisition retained")
        check(abs(midflight.passes.first!.maximumElevation - first.maximumElevation) < 0.5, "descending pass keeps peak")
        check(!midflight.passes.first!.startsBeforeWindow, "full active pass")
        let after = try await target.forecast(at: first.end.addingTimeInterval(1))
        check(after.passes.first!.start > first.end, "pass rolls forward")
        let bookmark = SatelliteSavedPass(satellite: record, observer: site, minimumElevation: 10, pass: first)
        let library = SatelliteLibrary(catalog: [record], saved: [bookmark], observer: site, locations: [.init(observer: site)])
        check(TVSatelliteTarget.sites(in: library) == [site], "duplicate observing sites merged")
        check(TVSatelliteTarget.preferred(in: library, id: nil) == record, "fallback when ISS is absent")
        try render(TVOrbitDashboard(target: target, data: forecast, error: nil, now: now),
                   name: "tracker", width: 1730, height: 732)
    }

    private static func checkGlobe() throws {
        func spot(_ id: String, lat: Double?, lon: Double?, home: SatelliteObserver?) -> TVGlobeSpot {
            let decode = RemoteDigitalDecode(id: id, time: Date(timeIntervalSince1970: 0), mode: "FT8", frequency: 14_074_000,
                snr: -9, audioOffset: 730, timingOffset: nil, message: "Test", station: id,
                grid: nil, latitude: lat, longitude: lon)
            return TVGlobeSpot(decode, home: home)
        }
        let origin = SatelliteObserver(latitude: 0, longitude: 0)
        let east = SatelliteObserver(latitude: 0, longitude: 179)
        let across = spot("PACIFIC", lat: 0, lon: -179, home: east)
        check(across.kilometers == 222, "short path across the date line")
        check(spot("HERE", lat: 0, lon: 0, home: origin).kilometers == 0, "coincident receiver")
        check(spot("NORTH", lat: 90, lon: 0, home: origin).kilometers == 10_008, "quarter great circle")
        check(spot("FAR", lat: 0, lon: 180, home: origin).kilometers == 20_015, "antipodes")
        check(spot("NO GRID", lat: nil, lon: nil, home: origin).kilometers == nil, "unknown station position")
        check(spot("NO SITE", lat: 2, lon: 2, home: nil).kilometers == nil, "unknown receiver position")
        let spots = [across, spot("NORTH", lat: 45, lon: 155, home: east), spot("SOUTH", lat: -35, lon: -100, home: east)]
        for lon in [0, 90, 180, -90] {
            try render(TVGlobeSurface(spots: spots, home: east, latitude: 20, longitude: Double(lon), rotationStart: nil),
                       name: "globe-\(lon)", width: 810, height: 750)
        }
    }

    private static func checkCamera() {
        let a = APRSMapTarget(id: "A", position: .init(latitude: 12, longitude: -179))
        let b = APRSMapTarget(id: "B", position: .init(latitude: 16, longitude: 179))
        let bad = APRSMapTarget(id: "Invalid", position: .init(latitude: 100, longitude: .nan))
        check(APRSMapNavigation.region(fitting: [bad]) == nil, "no viewport without valid coordinates")
        let region = APRSMapNavigation.region(fitting: [a, b, bad])!
        check(abs(region.center.longitude) == 180 && region.center.latitude == 14, "short date-line center")
        check(abs(region.span.longitudeDelta - 2.7) < 1e-6, "date-line span with padding")
        let closer = APRSMapCameraPolicy.zoomed(region, factor: 0.5)!
        check(closer.span.longitudeDelta == region.span.longitudeDelta / 2, "zoom in")
        check(closer.center.longitude == region.center.longitude, "center maintained")
        let wide = APRSMapCameraPolicy.zoomed(region, factor: 4096)!
        check(wide.span.longitudeDelta == 360 && wide.span.latitudeDelta == 180, "zoom out bounded")
        let tight = APRSMapCameraPolicy.zoomed(APRSMapNavigation.region(fitting: [a])!, factor: 1.0 / 4096)!
        check(tight.span.longitudeDelta == APRSMapCameraPolicy.minimumSpan, "zoom in bounded")
        check(APRSMapCameraPolicy.zoomed(region, factor: .nan) == nil, "nonfinite zoom rejected")
        check(APRSMapCameraPolicy.zoomed(region, factor: 0) == nil, "zero zoom rejected")
    }

    private static func checkAircraft() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func track(_ id: UInt32, _ lon: Double?, seconds: Double = 0) -> RemoteAircraftTrack {
            let time = start.addingTimeInterval(seconds)
            return RemoteAircraftTrack(id: id, callsign: id == 1 ? "TEST1234" : id == 2 ? "AAL0123" : nil, lastSeen: time,
                altitudeFeet: id == 1 ? 9_600 : 35_000, altitudeIsGNSS: id == 2, groundSpeedKnots: 430, trueTrackDegrees: 270,
                verticalRateFeetPerMinute: -1280, verticalRateIsGNSS: true,
                position: lon.map { .init(latitude: 28, longitude: $0, receivedAt: time) })
        }
        var nav = TVAircraftNavigation()
        let east = track(1, 179.99), west = track(2, -178), unknown = track(3, nil)
        check(unknown.title == "000003" && east.title == "TEST1234", "ICAO fallback and callsign")
        check(west.flight?.title == "American Airlines · AA123" && west.title == "AAL0123", "Airline and broadcast callsign")
        check(nav.region(for: [unknown]) == nil, "no invented aircraft coordinates")
        nav.update([east, west, unknown])
        check(nav.region(for: [east, west, unknown])!.span.longitudeDelta < 3, "aircraft span the date line")
        nav.select(east.id)
        let single = nav.region(for: [east, west])!
        check(abs(single.center.longitude - 179.99) < 0.001 && single.span.latitudeDelta >= 0.8, "follow one aircraft at regional scale")
        nav.scale(by: 0.5)
        let next = track(1, 179.995, seconds: 1)
        nav.update([next, west])
        let followed = nav.region(for: [next, west])!
        check(abs(followed.center.longitude - 179.995) < 0.001 && followed.span.latitudeDelta == single.span.latitudeDelta / 2,
              "follow moving fix at chosen zoom")
        check(nav.trail(for: next).count == 2, "trail ends at latest report")
        let across = track(1, -179.999, seconds: 3)
        nav.update([across])
        check(nav.trail(for: across).count == 1, "no line across the date line")
        for i in 1...80 { nav.update([track(1, -179.99, seconds: Double(i * 4 + 3))]) }
        check(nav.trail(for: track(1, -179.99, seconds: 323)).count == 75, "aircraft trail bounded")
        nav.update([track(1, nil), west])
        check(nav.zoom == 1 && nav.region(for: [track(1, nil), west])?.center.longitude == -178,
              "lost fix returns to overview")
        nav.update([west])
        check(nav.selection == nil && nav.trail(for: east).count == 1, "expired aircraft clears selection and trail")
        try render(TVAircraftDetails(track: east), name: "aircraft-details", width: 1222, height: 120)
        try render(TVAircraftDetails(track: west), name: "aircraft-airline", width: 1222, height: 120)
        try render(TVFlightArrivalBanner(track: west, follow: {}, dismiss: {}),
                   name: "aircraft-arrival", width: 1186, height: 115)
        try render(HStack(spacing: 18) {
            ForEach([32, 40, 42, 54], id: \.self) { size in
                FlightAlertMarker(title: west.title, trackDegrees: size == 32 ? nil : west.trueTrackDegrees,
                                  diameter: CGFloat(size))
            }
        }, name: "aircraft-markers", width: 280, height: 82)
        let state = RemoteAircraftState(running: true, receiving: true, canStop: true,
            receiver: "SDRplay RSP2pro · 123456 · Antenna A", status: "Receiving", receivers: [],
            messages: 0, tracks: [])
        try render(TVAircraftDashboard(state: state, pending: false, message: "", stop: {},
                                       watch: FlightWatch(input: "AA123")),
                   name: "aircraft-waiting", width: 1728, height: 841)
    }

    private static func checkSpectrum() throws {
        var radio = RemoteRadioStatus(receiver: "Test SDR", detail: "", running: true, receiving: true,
            canControl: true, frequency: 14_074_000, mode: "USB", minimumFrequency: 10_000_000,
            maximumFrequency: 30_000_000, step: 100, modes: ["USB"], profile: "", pinCount: 0, pins: [])
        for hz: UInt32 in [10_000_000, 14_074_001, 30_000_000] {
            check(TVTuning.frequency(TVTuning.mhz(hz), for: radio) == hz, "round trip \(hz) Hz")
        }
        check(TVTuning.frequency(" 14,074 ", for: radio) == 14_074_000, "comma decimal input")
        for invalid in ["", "NaN", "-17", "14..1", "1.4074e1", "9.999999", "30.000001", "4294.967296"] {
            check(TVTuning.frequency(invalid, for: radio) == nil, "reject invalid MHz input \(invalid)")
        }
        radio.maximumFrequency = .max
        check(TVTuning.frequency("4294.967295", for: radio) == UInt32.max, "maximum UInt32 frequency")
        var history = RemoteWaterfallHistory(depth: 3)
        check(TVSpectrumPlot.waterfall(history) == nil, "empty waterfall")
        func frame(_ sequence: Int, _ bins: [UInt8], frequency: UInt32 = 14_074_000) -> RemoteSpectrumFrame {
            .init(frequency: frequency, mode: "USB", sequence: sequence, lowerHz: 14_000_000,
                  upperHz: 14_150_000, levels: Data(bins))
        }
        check(history.append(frame(1, [1, 2, 3])), "accept initial frame")
        check(history.append(frame(2, [0, 128, 255])), "accept next frame")
        check(!history.append(frame(1, [99, 99, 99])), "reject late frame")
        let image = TVSpectrumPlot.waterfall(history)!
        check(image.width == 3 && image.height == 3 && image.bitsPerPixel == 8, "indexed waterfall geometry")
        check((image.dataProvider!.data! as Data) == Data([0, 128, 255, 1, 2, 3, 0, 0, 0]), "newest first, padding below")
        check(history.append(frame(1, [4, 5, 6], frequency: 14_075_000)), "sequence reset after retune")
        check((TVSpectrumPlot.waterfall(history)!.dataProvider!.data! as Data) == Data([4, 5, 6, 0, 0, 0, 0, 0, 0]),
              "old rows cleared after retune")
        // Exercise full-size history and clipping with a synthetic moving carrier.
        var full = RemoteWaterfallHistory(depth: 160)
        for t in 0..<180 {
            let center = 256 + Int(26 * sin(Double(t) / 25))
            let bins = (0..<512).map { bin -> UInt8 in
                let floor = 44 + ((bin * 73 + t * 59) % 31)
                let carrier = 238 - abs(center - bin) * 11
                return UInt8(max(floor, carrier))
            }
            full.append(frame(t, bins))
        }
        let plot = TVSpectrumPlot.waterfall(full)!
        check(plot.width == 512 && plot.height == 160, "full width and retained depth")
        check(full.rows.last?.first == UInt8(44 + (20 * 59 % 31)), "oldest twenty rows evicted")
        try render(TVSpectrumPlot(frame: full.frame!, history: full), name: "spectrum", width: 1730, height: 732)
    }
}
