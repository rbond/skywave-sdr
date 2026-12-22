import Foundation

/// Stable links used by screens, related reading and the offline guide.
enum SkywaveHelpTopic: String, CaseIterable, Identifiable, Sendable {
    case start, desk, squelch, waterfall, glossary
    case receivers, savedDiscovery, live, explorer, detection, watchlist, alerts, activity
    case monitoring, overnight, patrol, monitorLive, autoCaptures, monitorHistory, activityCalendar
    case report, reportDetail, reception, combined
    case profiles, bookmarks, patterns, compare, filters
    case bestBets, carriers, nextHour, worldMap, history, logbook, shortwaveGuide, arrivals
    case samples, guidedReview, readiness, quality, classifier, modelCheck, synthetic, retraining
    case signalID, idLibrary, idUnidentified, idMatches, idFavorites, idRecent, idAnalysis
    case idRecording, idTune, idJournal, idSave, idOffline, idFingerprints, idSchedule

    var id: Self { self }

    static let groups: [(title: String, topics: [Self])] = [
        ("Getting started", [.start, .desk, .squelch, .waterfall, .glossary]),
        ("Signal Discovery", [.receivers, .savedDiscovery, .live, .explorer, .detection, .watchlist, .activity, .alerts]),
        ("Background Monitoring", [.monitoring, .overnight, .patrol, .monitorLive, .autoCaptures, .monitorHistory, .activityCalendar]),
        ("Reports", [.report, .reportDetail, .reception, .combined]),
        ("Insights", [.profiles, .bookmarks, .patterns, .compare, .filters]),
        ("Shortwave", [.bestBets, .carriers, .nextHour, .worldMap, .history, .logbook, .arrivals, .shortwaveGuide]),
        ("Training samples", [.samples, .guidedReview, .readiness, .quality, .classifier, .modelCheck, .synthetic, .retraining]),
        ("Signal ID", [.signalID, .idLibrary, .idUnidentified, .idMatches, .idFavorites, .idRecent,
                       .idAnalysis, .idRecording, .idTune, .idSchedule, .idSave, .idJournal, .idOffline, .idFingerprints])
    ]

    var group: String { Self.groups.first { $0.topics.contains(self) }?.title ?? "" }
}

struct SkywaveHelpArticle: Identifiable, Sendable {
    enum Effect: String, Sendable { case listen, tune, save, background, model }

    struct Section: Sendable {
        let heading: String
        let effect: Effect?
        var lines: [String] = []
    }

    let id: SkywaveHelpTopic
    let title: String
    var keywords = ""
    var related: [SkywaveHelpTopic] = []
    var intro = ""
    var sections: [Section] = []
}

/// The source files also serve as readable documentation in the repository.
/// Keep search and validation independent of SwiftUI, the radio and the network.
struct SkywaveHelpCatalog: Sendable {
    typealias Topic = SkywaveHelpTopic
    typealias Article = SkywaveHelpArticle

    static let resources = ["HelpDiscovery", "HelpInsights", "HelpOvernight", "HelpSignalID"]
    static let bundled = SkywaveHelpCatalog(directory: Bundle.main.resourceURL ?? Bundle.main.bundleURL)
    private(set) var articles = [Topic: Article]()
    private(set) var errors = [String]()
    private var index = [IndexEntry]()

    init(directory: URL) {
        for file in Self.resources {
            do {
                let url = directory.appendingPathComponent(file + ".md")
                let contents = try String(contentsOf: url, encoding: .utf8)
                parse(contents, file: file)
            } catch { errors.append("Missing or unreadable \(file).md") }
        }
        for topic in Topic.allCases {
            guard let article = articles[topic] else {
                errors.append("Missing topic \(topic.rawValue)")
                continue
            }
            if article.intro.isEmpty || article.sections.isEmpty || article.related.isEmpty ||
                article.sections.contains(where: { $0.lines.isEmpty || $0.heading.isEmpty }) {
                errors.append("Incomplete topic \(topic.rawValue)")
            }
            for link in article.related where articles[link] == nil || link == topic {
                errors.append("Broken link \(topic.rawValue) → \(link.rawValue)")
            }
            index.append(IndexEntry(article))
        }
    }

    private mutating func parse(_ text: String, file: String) {
        var current: Topic?
        for line in text.split(whereSeparator: \.isNewline) {
            let value = line.trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }
            let invalid = "\(file).md · \(value)"
            if value.hasPrefix("# ") {
                let parts = value.dropFirst(2).components(separatedBy: " | ")
                current = nil
                guard parts.count == 2, let id = Topic(rawValue: parts[0]), articles[id] == nil, !parts[1].isEmpty
                else { errors.append(invalid); continue }
                current = id
                articles[id] = Article(id: id, title: parts[1])
                continue
            }
            guard let id = current, var article = articles[id] else { errors.append(invalid); continue }
            if value.hasPrefix("@keywords:") {
                article.keywords = String(value.dropFirst("@keywords:".count))
            } else if value.hasPrefix("@related:") {
                for key in value.dropFirst("@related:".count).split(separator: ",") {
                    if let related = Topic(rawValue: key.trimmingCharacters(in: .whitespaces)) {
                        article.related.append(related)
                    } else { errors.append(invalid) }
                }
            } else if value.hasPrefix("## ") {
                let parts = value.dropFirst(3).components(separatedBy: " | ")
                let effect = parts.count == 2 ? Article.Effect(rawValue: parts[1]) : nil
                if parts.count > 1 && effect == nil { errors.append(invalid) }
                article.sections.append(.init(heading: parts[0], effect: effect))
            } else if value.hasPrefix("@") || value.hasPrefix("#") {
                errors.append(invalid)
            } else if article.sections.isEmpty {
                if !article.intro.isEmpty { article.intro += " " }
                article.intro += value
            } else {
                article.sections[article.sections.count - 1].lines.append(value)
            }
            articles[id] = article
        }
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "i/q", with: "iq")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }

    private struct IndexEntry: Sendable {
        let id: Topic
        let title, keywords: String
        let headings, bodies: [String]
        init(_ article: Article) {
            id = article.id
            // Match from word boundaries so AM never finds “samples” and load never finds “download”.
            title = " " + normalize(article.title)
            keywords = " " + normalize([article.keywords, article.intro, id.group].joined(separator: " "))
            headings = article.sections.map { " " + normalize($0.heading) }
            bodies = article.sections.map { " " + normalize($0.lines.joined(separator: " ")) }
        }
    }

    struct Match: Identifiable {
        let id: Topic
        let section: Int?
        let score: Int
    }

    func search(_ text: String) -> [Match] {
        let query = Self.normalize(text)
        let ignore: Set<String> = ["a", "an", "are", "can", "did", "do", "does", "for", "get", "how", "i",
                                   "in", "is", "it", "my", "of", "on", "s", "t", "the", "there", "to", "unable",
                                   "what", "when", "where", "why", "will", "with", "you"]
        let words = query.split(separator: " ").map(String.init)
        let filtered = words.filter { !ignore.contains($0) }
        let terms = (filtered.isEmpty ? words : filtered).map { " " + $0 }
        guard !terms.isEmpty else { return [] }
        let phrase = terms.joined()
        return index.compactMap { entry -> Match? in
            var score = entry.title == phrase ? 80 : entry.title.contains(phrase) ? 40 : 0
            var weights = Array(repeating: 0, count: entry.headings.count)
            for term in terms {
                var weight = entry.title.contains(term) ? 12 : entry.keywords.contains(term) ? 5 : 0
                for i in weights.indices {
                    let hit = entry.headings[i].contains(term) ? 8 : entry.bodies[i].contains(term) ? 2 : 0
                    weights[i] += hit
                    weight = max(weight, hit)
                }
                guard weight > 0 else { return nil }
                score += weight
            }
            for i in weights.indices where entry.headings[i].contains(phrase) || entry.bodies[i].contains(phrase) {
                weights[i] += entry.headings[i].contains(phrase) ? 20 : 6
            }
            let best = weights.max() ?? 0
            let matchesTitle = terms.allSatisfy { entry.title.contains($0) }
            return Match(id: entry.id, section: best > 0 && !matchesTitle ? weights.firstIndex(of: best) : nil, score: score + best)
        }.sorted { $0.score == $1.score ? $0.id.rawValue < $1.id.rawValue : $0.score > $1.score }
    }
}
