import Foundation

@main struct SDRSetupFeatureCheck {
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        precondition(condition(), message)
    }

    static func ids(_ kind: SDRSetupReceiverKind, count: Int = 1, tv: Bool = true) -> Set<String> {
        Set(SDRSetupFeature.available(for: kind, rtlReceiverCount: count, includesBroadcastTV: tv).map(\.windowID))
    }

    static func main() throws {
        let rtl = ids(.rtlSDR), v4 = ids(.rtlSDRBlogV4), rsp = ids(.sdrplay)
        let hf: Set<String> = ["wspr", "am-scan", "hf-aviation", "shortwave-guide", "weather-fax", "navtex-inbox"]
        expect(rtl.isDisjoint(with: hf), "Unidentified RTL hardware cannot promise an HF workflow")
        expect(hf.isSubset(of: v4) && hf.isSubset(of: rsp), "Known HF receivers retain all HF-specific workflows")
        expect(rtl.contains("ft-activity") && rtl.contains("rtty") && rtl.contains("cb-radio"),
               "Generic RTL still supports digital-mode/RTTY band choices and CB reception")
        expect(!rtl.contains("broadcast-tv") && !v4.contains("broadcast-tv"), "RTL sample rates cannot support ATSC")
        expect(!ids(.sdrplay, tv: false).contains("broadcast-tv"), "Disabled TV edition never exposes its launcher")
        expect(rsp.contains("broadcast-tv") == SDRSetupFeature.broadcastTVIncluded,
               "An explicit true cannot expose TV when its window is compiled out")
        let defaultEdition = SDRSetupFeature.available(for: .sdrplay, rtlReceiverCount: 1)
        expect(defaultEdition.contains { $0.id == "broadcast-tv" } == SDRSetupFeature.broadcastTVIncluded,
               "Default edition behavior follows the compiled app")

        let singleOnly: Set<String> = ["gps-lab", "goes-weather"]
        expect(singleOnly.isSubset(of: rtl) && singleOnly.isSubset(of: v4), "A single RTL supports the external single-device workflows")
        for kind in [SDRSetupReceiverKind.rtlSDR, .rtlSDRBlogV4] {
            for count in [0, 2, 3, -1] {
                let multiple = ids(kind, count: count)
                expect(multiple.isDisjoint(with: singleOnly), "Ambiguous RTL device selection cannot offer GNSS or GOES")
                expect(ids(kind).subtracting(multiple) == singleOnly,
                       "Other receiver capabilities do not depend on the RTL device count")
            }
        }
        expect(ids(.sdrplay, count: 0) == ids(.sdrplay, count: 3), "RTL count must not remove SDRplay features")

        for kind in [SDRSetupReceiverKind.rtlSDR, .rtlSDRBlogV4, .sdrplay] {
            let features = SDRSetupFeature.available(for: kind, rtlReceiverCount: 1)
            expect(features.contains { $0.windowID == "sstv-decode" && $0.group == .signals },
                   "SSTV Decode is available from Signal exploration for every SDR")
            expect(Set(features.map(\.id)).count == features.count, "Window IDs uniquely identify feature rows")
            expect(features.allSatisfy { !$0.title.isEmpty && !$0.detail.isEmpty }, "Every launcher describes its purpose")
            expect(features.filter { $0.group == .essentials }.first?.windowID == "receiver", "Receiver Desk starts each receiver's feature list")
            expect(Set(features.map(\.group)) == Set(SDRSetupFeatureGroup.allCases), "All navigation groups are populated")
        }
        let rspCellular = SDRSetupFeature.available(for: .sdrplay, rtlReceiverCount: 1).first { $0.id == "cellular-explorer" }!
        let rtlCellular = SDRSetupFeature.available(for: .rtlSDR, rtlReceiverCount: 1).first { $0.id == "cellular-explorer" }!
        expect(rspCellular.detail.contains("1900") && rtlCellular.detail.contains("requires SDRplay"),
               "Cellular exploration describes model-specific band coverage")
        try validateWindowDestinations()
        print("SDR Setup feature checks passed (TV compiled: \(SDRSetupFeature.broadcastTVIncluded)).")
    }

    /// Resolve every catalog destination against the app's actual window
    /// declarations after honoring the same edition condition. This catches
    /// stale launchers and destinations that exist only in another edition.
    static func validateWindowDestinations() throws {
        let source = try String(contentsOfFile: "SkywaveSDR/SkywaveApp.swift", encoding: .utf8)
        let lines = source.components(separatedBy: .newlines)
        let expression = try NSRegularExpression(pattern: #"\bWindow(?:Group)?\([^\n]*?\bid\s*:\s*"([^"]+)""#)
        var available: Set<String> = []
        var conditionalStack: [Bool] = []
        var tvWindowFound = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#if ") {
                let condition = trimmed.dropFirst(4)
                if condition == "!SKYWAVE_WITHOUT_ATSC" { conditionalStack.append(SDRSetupFeature.broadcastTVIncluded) }
                else if condition == "SKYWAVE_WITHOUT_ATSC" { conditionalStack.append(!SDRSetupFeature.broadcastTVIncluded) }
                else { conditionalStack.append(true) }
                continue
            }
            if trimmed == "#else" {
                expect(!conditionalStack.isEmpty, "Balanced app edition branches")
                conditionalStack[conditionalStack.count - 1].toggle()
                continue
            }
            if trimmed == "#endif" { expect(conditionalStack.popLast() != nil, "Balanced app edition blocks"); continue }
            for match in expression.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                guard let range = Range(match.range(at: 1), in: line) else { continue }
                let destination = String(line[range])
                if destination == "broadcast-tv" {
                    tvWindowFound = true
                    expect(conditionalStack.contains(SDRSetupFeature.broadcastTVIncluded), "TV is guarded by its app edition")
                }
                if !conditionalStack.contains(false) { available.insert(destination) }
            }
        }
        expect(conditionalStack.isEmpty && tvWindowFound, "The app retains its edition-guarded TV declaration")
        expect(available.contains("broadcast-tv") == SDRSetupFeature.broadcastTVIncluded, "App and catalog use the same TV edition")
        for kind in [SDRSetupReceiverKind.rtlSDR, .rtlSDRBlogV4, .sdrplay] {
            for tv in [true, false] {
                let missing = ids(kind, tv: tv).subtracting(available)
                expect(missing.isEmpty, "Every visible launcher has an app window: \(missing.sorted())")
            }
        }
    }
}
