import Foundation

/// Render the Mac catalog into a single offline file. The source Markdown and
/// recorded waterfall data stay in the Mac target and are never copied by hand.
@main struct ExportGuide {
    typealias Topic = SkywaveHelpTopic
    typealias Article = SkywaveHelpArticle

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func format(_ line: String) -> String {
        escape(line).replacingOccurrences(of: #"\*\*(.+?)\*\*"#, with: "<strong>$1</strong>", options: .regularExpression)
    }

    private static func effect(_ value: Article.Effect) -> String {
        switch value {
        case .listen: "Keeps the dial in place"
        case .tune: "Can retune the receiver"
        case .save: "Saves data"
        case .background: "Runs in the background"
        case .model: "Machine learning"
        }
    }

    private static func body(_ lines: [String]) -> String {
        var result = ""
        var list = ""
        for line in lines {
            let ordered = line.range(of: #"^\d+\. "#, options: .regularExpression)
            let next = ordered != nil ? "ol" : line.hasPrefix("- ") ? "ul" : ""
            if list != next {
                if !list.isEmpty { result += "</\(list)>" }
                list = next
                if !list.isEmpty { result += "<\(list)>" }
            }
            if list.isEmpty {
                result += "<p>\(format(line))</p>\n"
            } else {
                let text = ordered.map { line[$0.upperBound...] } ?? line.dropFirst(2)
                result += "<li>\(format(String(text)))</li>\n"
            }
        }
        if !list.isEmpty { result += "</\(list)>" }
        return result
    }

    private struct Model: Decodable {
        let version: String
        let minimumScore: Double
        let minimumLead: Double
    }

    static func main() throws {
        let args = CommandLine.arguments.map { URL(fileURLWithPath: $0) }
        let templates = args[1], resources = args[2], destination = args[3]
        let catalog = SkywaveHelpCatalog(directory: resources)
        guard catalog.errors.isEmpty else {
            print(catalog.errors.joined(separator: "\n"))
            exit(1)
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            let prior = try String(contentsOf: destination, encoding: .utf8)
            guard prior.prefix(512).contains("<title>Skywave Help · Offline edition</title>") else {
                print("Choose a new filename. This file is not an existing offline guide.")
                exit(1)
            }
        }

        let model = try JSONDecoder().decode(Model.self, from: Data(contentsOf:
            resources.appendingPathComponent("SkywaveModulationReport.json")))
        let examples = try String(contentsOf: resources.appendingPathComponent("ClassifierExamples.json"), encoding: .utf8)
        let demo = try String(contentsOf: templates.appendingPathComponent("Classifier.html"), encoding: .utf8)
            .replacingOccurrences(of: "{{VERSION}}", with: escape(model.version))
            .replacingOccurrences(of: "{{SCORE}}", with: String(model.minimumScore))
            .replacingOccurrences(of: "{{LEAD}}", with: String(model.minimumLead))
        func link(_ id: Topic) -> String {
            "<a href=\"#\(id.rawValue)\">\(escape(catalog.articles[id]!.title))</a>"
        }

        var index = "", articles = "", count = 0
        for (title, topics) in Topic.groups {
            index += "<section><h2>\(escape(title))</h2>\n"
            for id in topics {
                let article = catalog.articles[id]!
                index += link(id)
                count += 1
                articles += """
                <article id="\(id.rawValue)" data-alias="\(escape(article.keywords))">
                <div class="eyebrow">\(escape(title)) &nbsp; / &nbsp; \(String(format: "%02d", count)) of \(catalog.articles.count)</div>
                <h1>\(escape(article.title))</h1><p class="intro">\(format(article.intro))</p>
                """
                if article.related.contains(.classifier) {
                    articles += "<div class=\"learn\">\(link(.classifier))</div>"
                }
                for (position, section) in article.sections.enumerated() {
                    articles += "<h2>\(escape(section.heading))</h2>\n"
                    if let tag = section.effect {
                        articles += "<span class=\"effect \(tag.rawValue)\">\(effect(tag))</span>"
                    }
                    if id == .classifier && position == 0 {
                        articles += body([section.lines[0]]) + demo + body(Array(section.lines.dropFirst()))
                    } else {
                        articles += body(section.lines)
                    }
                }
                articles += """
                <footer><b>Related topics</b><div>\(article.related.map(link).joined())</div>
                <a class="top" href="#guide">↑ &nbsp; Contents</a></footer></article>\n
                """
            }
            index += "</section>\n"
        }
        let page = try String(contentsOf: templates.appendingPathComponent("Guide.html"), encoding: .utf8)
            .replacingOccurrences(of: "{{COUNT}}", with: String(count))
            .replacingOccurrences(of: "{{INDEX}}", with: index)
            .replacingOccurrences(of: "{{ARTICLES}}", with: articles)
            // Data lives outside the article elements so it never enters the search index.
            .replacingOccurrences(of: "{{EXAMPLES}}", with: examples.replacingOccurrences(of: "<", with: #"\u003c"#))
        try page.write(to: destination, atomically: true, encoding: .utf8)
        print("Wrote \(count) topics to \(destination.path)")
    }
}
