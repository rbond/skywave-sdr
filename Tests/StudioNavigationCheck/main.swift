import Foundation

func check(_ condition: @autoclosure () -> Bool, _ description: String) {
    if !condition() { fatalError(description) }
}

let expected = [
    ("WORKSPACE", "receiver-setup iphone-remote listening-guide signal-discovery signal-id sstv-decode transmission-inbox background-monitoring activity-calendar net-schedule"),
    ("Scan", "fm-scan am-scan scan-pins antenna-test"),
    ("Weather", "noaa-wx aviation-wx hd-weather goes-weather weather-sensors navtex-inbox balloon-tracker uat-weather weather-fax"),
    ("Positioning", "satellite-planner aircraft-map acars-inbox ais-map aprs-map aprs-is-map kenwood-aprs radtel-aprs vdl-inbox gps-lab"),
    ("Channel Lists", "hf-aviation broadcast-tv cb-radio gmrs-radio frs-radio murs-radio railroad-radio marine-vhf amateur-radio rtty shortwave-guide digital-voice-hotspot meshtastic-explorer wifi bluetooth"),
    ("D-STAR", "dstar-listening dstar-data"),
    ("Nearby", "nearby-radio nearby-repeaters"),
    ("Spectrum", "us-spectrum-chart arrl-spectrum-chart rf-band-guide cellular-explorer"),
    ("Space Weather", "space-weather wspr ft-activity"),
    ("Emcom", "nws-location-weather emergency-frequencies auxfog-guide"),
    ("FCC and Radio News", "fcc-news arrl-news"),
    ("Software Credits", "radio-software-credits"),
]
let categories = ReceiverAppCatalog.categories
let all = ReceiverAppCatalog.apps
let byID = ReceiverAppCatalog.byID
#if SKYWAVE_WITHOUT_ATSC
let hasTV = false
#else
let hasTV = true
#endif

check(categories.map(\.title) == expected.map(\.0), "Classic category titles or order changed")
for (category, (_, ids)) in zip(categories, expected) {
    let targets = ids.split(separator: " ").map(String.init).filter { hasTV || $0 != "broadcast-tv" }
    check(category.apps.map(\.id) == targets, "Wrong shortcuts in \(category.title)")
}
check(Set(all.map(\.id)).count == all.count, "Duplicate window destinations")
check(all.allSatisfy { !$0.icon.isEmpty && !$0.title.isEmpty }, "Shortcut missing label or icon")
check(byID["satellite-planner"]?.icon == "satellite", "Lost custom satellite image")
check(byID["signal-discovery"]?.title == "Signal Discovery", "Lost Signal Discovery")
check((byID["broadcast-tv"] != nil) == hasTV, "Broadcast TV edition gate")

// Compare against the actual window declarations without constructing the app.
let source = try String(contentsOfFile: "SkywaveSDR/SkywaveApp.swift", encoding: .utf8)
let declaration = try NSRegularExpression(pattern: #"\bWindow\("[^"]*",\s*id:\s*"([^"]+)""#)
let scenes = Set(declaration.matches(in: source, range: NSRange(source.startIndex..., in: source)).map {
    (source as NSString).substring(with: $0.range(at: 1))
})
let missing = Set(all.map(\.id)).subtracting(scenes)
check(missing.isEmpty, "Catalog IDs without window scenes: \(missing)")

func search(_ value: String) -> [String] { ReceiverAppCatalog.search(value).map(\.id) }
check(search("DSTAR") == ["dstar-listening", "dstar-data"], "Category search and punctuation")
check(search(" WiFi ") == ["wifi"], "Wi-Fi spelling")
check(search("aprs LOCAL") == ["aprs-map"], "Unordered words")
check(search("SSTV") == ["sstv-decode"] && search("slow scan TV") == ["sstv-decode"]
      && search("slow-scan television") == ["sstv-decode"], "SSTV Decode and its full name are searchable")
check(search("Background Monitoring") == ["background-monitoring"], "Monitoring workspace search")
check(search("Net Schedule") == ["net-schedule"], "Schedule search")
check(search("scan pins") == ["scan-pins"], "Scan search")
check(search("public safety") == ["nearby-radio"] && search("FCC radio listings") == ["nearby-radio"],
      "FCC directory is searchable by both its window title and sidebar label")
check(search("WORKSPACE") == categories[0].apps.map(\.id), "Workspace search")
check(search("broadcast tv") == (hasTV ? ["broadcast-tv"] : []), "Edition-specific search")
check(search("...").isEmpty && search("No match").isEmpty, "Invalid results")

let key = ReceiverAppFavorites.preferenceKey
let suite = "StudioNavigation-\(UUID())"
let prefs = UserDefaults(suiteName: suite)!
defer { prefs.removePersistentDomain(forName: suite) }
var favorites = ReceiverAppFavorites()
check(favorites.apps.map(\.id) == ["signal-id", "aircraft-map", "aprs-map", "transmission-inbox"], "Initial favorites")
let extra = byID["signal-discovery"]!
favorites.toggle(extra)
check(favorites.apps.first == extra, "New favorite should be visible")
favorites.move(extra, by: -1)
check(favorites.apps.first == extra, "First favorite moved off the list")
favorites.move(extra, by: 1)
prefs.set(favorites.rawValue, forKey: key)
let restored = ReceiverAppFavorites(rawValue: prefs.string(forKey: key)!)
check(restored == favorites && restored.apps[1] == extra, "Favorite order did not persist")
favorites.toggle(extra)
check(!favorites.contains(extra), "Unstar did not remove favorite")
for app in favorites.apps { favorites.toggle(app) }
check(ReceiverAppFavorites(rawValue: favorites.rawValue).apps.isEmpty, "Empty favorites should remain empty")
favorites = ReceiverAppFavorites(rawValue: "signal-id,broadcast-tv,,unknown,signal-id,aircraft-map")
check(favorites.apps.map(\.id) == (hasTV ? ["signal-id", "broadcast-tv", "aircraft-map"] : ["signal-id", "aircraft-map"]),
      "Duplicate or unavailable IDs appeared in favorites")
favorites.move(byID["aircraft-map"]!, by: -1)
check(favorites.apps[favorites.apps.count - 2].id == "aircraft-map" && favorites.rawValue.contains("broadcast-tv"),
      "Reorder must skip, but retain, unavailable IDs")
print("PASS  \(all.count) apps, \(categories.count) categories, live window IDs, search and favorite order")
