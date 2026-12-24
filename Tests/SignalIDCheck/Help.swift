import Foundation
import CoreML
@testable import SkywaveSDR

func checkSkywaveHelp(_ folder: URL) throws {
    typealias Topic = SkywaveHelpTopic
    let build = ProcessInfo.processInfo.environment["SKYWAVE_SIGNAL_BUILD"] ?? ".build/SignalID-Mac"
    let resources = URL(fileURLWithPath: build).appendingPathComponent("Build/Products/Debug/SkywaveSDR.app/Contents/Resources")
    let catalog = SkywaveHelpCatalog(directory: resources)
    precondition(catalog.errors.isEmpty, catalog.errors.joined(separator: "\n"))
    let contents = Topic.groups.flatMap(\.topics)
    precondition(contents.count == Topic.allCases.count && Set(contents) == Set(Topic.allCases))
    for file in SkywaveHelpCatalog.resources {
        let bundled = try Data(contentsOf: resources.appendingPathComponent(file + ".md"))
        let original = try Data(contentsOf: URL(fileURLWithPath: "SkywaveSDR/\(file).md"))
        precondition(bundled == original, "Rebuild the Mac app to refresh \(file)")
    }
    for topic in contents {
        let article = catalog.articles[topic]!
        precondition(catalog.search(article.title).first?.id == topic, article.title)
        precondition(Set(article.related).count == article.related.count, "Duplicate link in \(article.title)")
        for section in article.sections {
            for line in section.lines {
                let text = try AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
                precondition(!String(text.characters).contains("**") && text.runs.allSatisfy { $0.link == nil }, line)
            }
        }
    }
    let queries: [(String, Topic)] = [
        ("Background Monitoring", .monitoring), ("Monitor this band", .monitoring),
        ("Filter DC spikes", .monitoring),
        ("Listen Along", .monitorLive), ("Automatic Captures", .autoCaptures),
        ("next band", .monitorLive), ("training samples collected", .monitorLive),
        ("Monitoring history", .monitorHistory), ("Activity Calendar", .activityCalendar),
        ("Signal Journal", .idJournal), ("Band Patrol", .patrol),
        ("Waterfall Inspector", .idJournal), ("fine span", .idJournal),
        ("Overnight monitoring", .overnight),
        ("no SDR connected", .savedDiscovery), ("check for SDRs", .savedDiscovery),
        ("guided review", .guidedReview), ("restore skipped", .guidedReview),
        ("adaptive squelch", .squelch), ("correct historical profile", .profiles),
        ("train & compare", .retraining), ("CNN readiness", .readiness),
        ("review priorities", .readiness), ("training history", .retraining),
        ("Where is the Freeze button?", .waterfall), ("How do I create a bookmark?", .bookmarks),
        ("why is Live only empty?", .bestBets), ("where is watch", .watchlist), ("why is record disabled", .live),
        ("where do I load the test recording", .idRecording), ("Apply range & detect", .explorer),
        ("sensitivity", .detection), ("why is compared 0", .modelCheck), ("I/Q", .glossary),
        ("dBFS", .glossary), ("shortwave AM", .desk), ("download the entire library", .idOffline),
        ("when will it return", .patterns), ("last SEEN", .live), ("where is the morning report", .report),
        ("Core ML", .classifier), ("machine learning", .classifier), ("AM depth", .classifier),
        ("SkywaveModulation", .classifier), ("How does the Core ML classifier work?", .classifier)
    ]
    for (text, topic) in queries {
        precondition(catalog.search(text).first?.id == topic, "Wrong help result for \(text)")
    }
    let monitoringLinks: [(Topic, Set<Topic>)] = [
        (.monitoring, [.monitorLive, .monitorHistory, .autoCaptures, .overnight, .patrol, .activityCalendar]),
        (.autoCaptures, [.idJournal, .samples, .watchlist]),
        (.activityCalendar, [.idJournal, .monitorHistory, .profiles]),
        (.idJournal, [.autoCaptures, .activityCalendar]),
        (.waterfall, [.monitorLive])
    ]
    for (topic, links) in monitoringLinks {
        precondition(links.isSubset(of: catalog.articles[topic]!.related), "Missing monitoring links for \(topic)")
    }
    print("PASS: monitoring Help search, Signal Journal, playback, capture and Activity Calendar links")
    for topic: Topic in [.modelCheck, .synthetic, .samples, .guidedReview, .quality, .idMatches] {
        precondition(catalog.articles[topic]!.related.contains(.classifier))
    }
    try checkClassifierHelp(resources)
    precondition(catalog.search("Record watched signals on the dial").contains { $0.id == .watchlist && $0.section != nil })
    precondition(catalog.search("…").isEmpty && catalog.search("unfindablezzzz").isEmpty)
    let invalid = folder.appendingPathComponent("bad-guide")
    try FileManager.default.createDirectory(at: invalid, withIntermediateDirectories: true)
    try "# live | Test\n@related: unknownLink\n# live | Duplicate".write(
        to: invalid.appendingPathComponent("HelpDiscovery.md"), atomically: true, encoding: .utf8)
    let errors = SkywaveHelpCatalog(directory: invalid).errors
    precondition(errors.contains { $0.contains("unknownLink") } && errors.contains { $0.contains("Duplicate") })
    print("PASS: \(contents.count) bundled help topics, contents, related links, action searches and malformed guide checks")
}

/// Verify the archived walkthrough against the app's actual model, including
/// the two scores displayed before Skywave applies its acceptance rules.
private func checkClassifierHelp(_ resources: URL) throws {
    let bytes = try Data(contentsOf: resources.appendingPathComponent("ClassifierExamples.json"))
    let source = try Data(contentsOf: URL(fileURLWithPath: "SkywaveSDR/ClassifierExamples.json"))
    precondition(bytes == source)
    let examples = try JSONDecoder().decode(ClassifierExamples.self, from: bytes)
    let report = try JSONDecoder().decode(SignalClassifier.Benchmark.self, from: Data(contentsOf:
        resources.appendingPathComponent("SkywaveModulationReport.json")))
    precondition(report.version == "2.0" && SignalClassifier.version == report.version)
    precondition(report.training == 13_200 && report.examples.map(\.family) == SignalClassifier.families)
    let config = MLModelConfiguration()
    config.computeUnits = .cpuOnly
    let model = try MLModel(contentsOf: resources.appendingPathComponent("SkywaveModulation.mlmodelc"), configuration: config)
    let key = model.modelDescription.predictedProbabilitiesName!
    func check(_ item: ClassifierExamples.Example, _ image: TrainingWaterfall) throws {
        precondition(item.span == Int(Double(image.originalColumns) * image.effectiveBinHz))
        let shape = SignalShape(image)
        precondition(shape.features.count == 29)
        let prediction = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: shape.features))
        let distribution = prediction.featureValue(for: key)!.dictionaryValue
        let scores = Dictionary(uniqueKeysWithValues: SignalClassifier.families.map { ($0, distribution[$0]!.doubleValue) })
        let ranked = scores.sorted { $0.value > $1.value }
        precondition(ranked[0].key == item.first && ranked[1].key == item.second)
        precondition(abs(ranked[0].value - item.top) < 0.00001 && abs(ranked[1].value - item.next) < 0.00001)
        precondition(item.result == SignalClassifier.decision(scores, binHz: shape.binHz))
    }
    for (i, item) in examples.sweep.enumerated() {
        let depth = 2 * i
        precondition(item.result == (depth < 28 ? "Carrier" : depth < 50 ? "Unknown" : "AM"))
        // Each AM frame uses a fixed 32-column crop, sampled at 250 Hz per bin.
        try check(item, TrainingWaterfall(pixels: Array(item.pixels), originalRows: 32,
                                          originalColumns: 32, effectiveBinHz: 250))
    }
    precondition(report.examples.count == examples.families.count)
    for original in report.examples {
        let item = examples.families[ClassifierExamples.Source(rawValue: original.family)!]!
        precondition(item.pixels == original.pixels)
        try check(item, original.image())
    }
    print("PASS: 51 AM depths and 11 family examples agree with the compiled model and decision rules")
}
