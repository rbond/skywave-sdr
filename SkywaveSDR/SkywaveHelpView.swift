import SwiftUI

struct HelpPage: Hashable {
    let topic: SkywaveHelpTopic
    var section: Int?
}

@MainActor @Observable
final class HelpReader {
    var query = ""
    private(set) var page: HelpPage
    private(set) var back = [HelpPage]()
    private(set) var forward = [HelpPage]()

    init(_ page: HelpPage) { self.page = page }

    func visit(_ next: HelpPage) {
        query = ""
        guard page != next else { return }
        back.append(page)
        forward.removeAll()
        page = next
    }

    func move(backward: Bool) {
        query = ""
        if backward, let previous = back.popLast() {
            forward.append(page)
            page = previous
        } else if !backward, let next = forward.popLast() {
            back.append(page)
            page = next
        }
    }
}

/// A snapshot keeps the panel still when signals come and go. The closure is
/// evaluated on click only. No radio or editor is handed to the reader.
struct HelpContext: Identifiable {
    let id: SkywaveHelpTopic
    let status: String?
}

struct SkywaveHelpButton: View {
    private let topic: SkywaveHelpTopic
    private let status: () -> String?
    private let compact: Bool
    private let label: String
    @State private var context: HelpContext?

    init(_ topic: SkywaveHelpTopic, status: @autoclosure @escaping () -> String? = nil,
         compact: Bool = false, label: String = "Help") {
        self.topic = topic
        self.status = status
        self.compact = compact
        self.label = label
    }

    var body: some View {
        Button {
            context = HelpContext(id: topic, status: status())
        } label: {
            if compact {
                Image(systemName: "questionmark.circle").font(.body).frame(width: 18, height: 18)
            } else {
                Label(label, systemImage: "questionmark.circle").labelStyle(.titleAndIcon)
            }
        }
        .buttonStyle(.borderless)
        .controlSize(.regular)
        .fixedSize()
        .foregroundStyle(Color.accentColor)
        .accessibilityLabel("Help for " + title)
        .help("Help for " + title)
        .popover(item: $context) { snapshot in
            QuickHelp(context: snapshot) { context = nil }
                .font(.body).foregroundStyle(.primary).controlSize(.regular)
                .buttonStyle(.automatic).lineLimit(nil)
        }
    }

    private var title: String { SkywaveHelpCatalog.bundled.articles[topic]?.title ?? "this screen" }
}

struct QuickHelp: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let context: HelpContext
    let close: () -> Void
    @State private var reader: HelpReader
    @Environment(\.openWindow) private var openWindow

    init(context: HelpContext, close: @escaping () -> Void) {
        self.context = context
        self.close = close
        _reader = State(initialValue: HelpReader(HelpPage(topic: context.id)))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if studio {
                    Image(systemName: "questionmark.circle.fill")
                        .foregroundStyle(StudioDeskColors.highlight)
                        .accessibilityHidden(true)
                }
                HelpHistory(reader: reader)
                HelpSearch(reader: reader)
                Button(action: close) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Close help")
                    .keyboardShortcut(.cancelAction)
            }.padding(12)
            Divider()
            if reader.query.isEmpty {
                HelpArticleView(reader: reader, status: reader.page.topic == context.id ? context.status : nil)
            } else {
                HelpContents(reader: reader)
            }
            Divider()
            HStack {
                if reader.page.topic != context.id {
                    Button("This screen") { reader.visit(HelpPage(topic: context.id)) }
                }
                Spacer()
                Button("Open Full Guide", systemImage: "book") {
                    SkywaveHelpGuide.show(reader.page, query: reader.query)
                    close()
                    openWindow(id: SkywaveHelpGuide.windowID)
                }
            }.padding(12)
            .background(studio ? StudioDeskColors.surface : Color.clear)
        }
        .frame(width: studio ? 454 : 422, height: 488)
        .studioDetailCanvas(studio)
    }
}

/// A separate, resizable window so the guide can sit next to the receiver.
struct SkywaveHelpGuide: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    static let windowID = "skywave-help"
    private static let guide = HelpReader(HelpPage(topic: .start))
    private let reader: HelpReader

    init(reader: HelpReader? = nil) { self.reader = reader ?? Self.guide }

    static func home() { show(HelpPage(topic: .start), query: "") }

    fileprivate static func show(_ page: HelpPage, query: String) {
        guide.visit(page)
        guide.query = query
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if studio {
                    StudioToolHeading(title: "Skywave Help", symbol: "book",
                                      subtitle: "\(SkywaveHelpCatalog.bundled.articles.count) offline topics")
                        .padding([.top, .horizontal], 14)
                }
                HelpSearch(reader: reader).padding(14)
                Divider()
                HelpContents(reader: reader)
            }
            .frame(width: 256)
            .background { if studio { StudioDeskColors.rail } else { Rectangle().fill(.bar) } }
            Divider()
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    HelpHistory(reader: reader)
                    Button { reader.visit(HelpPage(topic: .start)) } label: { Image(systemName: "house") }
                        .buttonStyle(.plain).help("Getting started").accessibilityLabel("Getting started")
                    Spacer()
                    if studio {
                        Text(reader.page.topic.group).font(.callout.weight(.medium)).foregroundStyle(StudioDeskColors.highlight)
                    } else {
                        Label("Available offline", systemImage: "book.closed")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }.padding(.horizontal, 20).frame(height: 54)
                    .background(studio ? StudioDeskColors.surface : Color.clear)
                Divider()
                HelpArticleView(reader: reader, full: true)
            }
        }.frame(minWidth: 720, minHeight: 476)
            .studioToolWindow()
    }
}

private struct HelpHistory: View {
    let reader: HelpReader

    var body: some View {
        HStack(spacing: 4) {
            ForEach([true, false], id: \.self) { back in
                Button { reader.move(backward: back) } label: {
                    Image(systemName: back ? "chevron.left" : "chevron.right")
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .disabled(back ? reader.back.isEmpty : reader.forward.isEmpty)
                    .accessibilityLabel(back ? "Back" : "Forward")
                    .help(back ? "Back" : "Forward")
            }
        }
    }
}

private struct HelpSearch: View {
    @Bindable var reader: HelpReader
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Button { focused = true } label: { Image(systemName: "magnifyingglass") }
                .accessibilityLabel("Search help").keyboardShortcut("f")
            TextField("Search Skywave Help", text: $reader.query)
                .focused($focused).textFieldStyle(.plain).onSubmit {
                    if let first = SkywaveHelpCatalog.bundled.search(reader.query).first {
                        reader.visit(HelpPage(topic: first.id, section: first.section))
                    }
                }
            if !reader.query.isEmpty {
                Button { reader.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .accessibilityLabel("Clear search")
            }
        }.buttonStyle(.plain)
            .padding(.horizontal, 9).frame(height: 28)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
    }
}

private struct HelpContents: View {
    @Environment(\.studioMapDetail) private var studio
    let reader: HelpReader
    private let catalog = SkywaveHelpCatalog.bundled

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if reader.query.isEmpty {
                        ForEach(SkywaveHelpTopic.groups, id: \.title) { group in
                            header(group.title)
                            ForEach(group.topics) { topic in
                                row(HelpPage(topic: topic)).id(topic)
                            }
                        }
                    } else {
                        let results = catalog.search(reader.query)
                        if results.isEmpty {
                            ContentUnavailableView("No topics found", systemImage: "magnifyingglass",
                                description: Text("Try fewer words, a button name or a term such as noise floor."))
                            Button("Browse all topics") { reader.query = "" }.frame(maxWidth: .infinity)
                        } else {
                            header(results.count == 1 ? "1 result" : "\(results.count) results")
                            ForEach(results) { result in
                                row(HelpPage(topic: result.id, section: result.section))
                            }
                        }
                    }
                }.padding(.horizontal, 10).padding(.bottom, 16)
            }
            .onChange(of: reader.page, initial: true) { _, page in proxy.scrollTo(page.topic) }
            .onChange(of: reader.query) { _, query in
                if query.isEmpty { proxy.scrollTo(reader.page.topic) }
            }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.callout.bold()).foregroundStyle(studio ? StudioDeskColors.secondary : Color.secondary)
            .padding(.leading, 9).padding(.top, 14).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func row(_ page: HelpPage) -> some View {
        if let article = catalog.articles[page.topic] {
            let active = reader.page.topic == page.topic && reader.query.isEmpty
            Button { reader.visit(page) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(article.title).fontWeight(active ? .semibold : .regular)
                    if !reader.query.isEmpty {
                        Text(page.section.map { article.sections[$0].heading } ?? page.topic.group)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(active && studio ? StudioDeskColors.highlight : Color.primary)
                    .background(active ? (studio ? StudioDeskColors.accent : Color.accentColor).opacity(0.17) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
        }
    }
}

private struct HelpArticleView: View {
    let reader: HelpReader
    var status: String?
    var full = false

    var body: some View {
        let page = reader.page
        if let article = SkywaveHelpCatalog.bundled.articles[page.topic] {
            HelpArticleBody(reader: reader, article: article, status: status, full: full)
                .id(page).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("Help topic unavailable", systemImage: "book.closed",
                description: Text("Reopen Skywave from a complete app bundle."))
        }
    }
}

private struct HelpArticleBody: View {
    @Environment(\.studioMapDetail) private var studio
    let reader: HelpReader
    let article: SkywaveHelpArticle
    let status: String?
    let full: Bool
    @State private var expanded: Set<Int>

    init(reader: HelpReader, article: SkywaveHelpArticle, status: String?, full: Bool) {
        self.reader = reader
        self.article = article
        self.status = status
        self.full = full
        _expanded = State(initialValue: [reader.page.section ?? 0])
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !studio || !full {
                        Text(article.id.group.uppercased()).font(.caption.bold()).tracking(1.2)
                            .foregroundStyle(studio ? StudioDeskColors.highlight : Color.accentColor)
                    }
                    Text(article.title).font(full ? .largeTitle.bold() : .title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    paragraph(article.intro)
                    if article.related.contains(.classifier), let explainer = SkywaveHelpCatalog.bundled.articles[.classifier] {
                        Button(explainer.title, systemImage: "waveform.path.ecg") {
                            reader.visit(HelpPage(topic: .classifier))
                        }.buttonStyle(.link).multilineTextAlignment(.leading)
                    }
                    if let status, !status.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            Label("When you opened Help", systemImage: "info.circle").font(.callout.bold())
                            Text(status).fixedSize(horizontal: false, vertical: true)
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
                    }
                    if full {
                        let all = expanded.count == article.sections.count
                        Button(all ? "Collapse all" : "Expand all") {
                            expanded = all ? [] : Set(article.sections.indices)
                        }.buttonStyle(.link)
                    }
                    ForEach(article.sections.indices, id: \.self) { i in
                        if !studio { Divider() }
                        section(article.sections[i], index: i)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .studioToolPanel(studio, padding: full ? 14 : 10).id(i)
                    }
                    Divider()
                    Text("Related topics").font(.headline).accessibilityAddTraits(.isHeader)
                    ForEach(article.related) { topic in
                        if let related = SkywaveHelpCatalog.bundled.articles[topic] {
                            Button { reader.visit(HelpPage(topic: topic)) } label: {
                                HStack {
                                    Text(related.title).multilineTextAlignment(.leading)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.link)
                        }
                    }
                }.padding(full ? 26 : 17).frame(maxWidth: 720, alignment: .leading)
                    .frame(maxWidth: .infinity)
            }.onAppear {
                if let target = reader.page.section { proxy.scrollTo(target, anchor: .top) }
            }
        }
    }

    private func section(_ section: SkywaveHelpArticle.Section, index: Int) -> some View {
        let open = expanded.contains(index)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                if open { expanded.remove(index) } else { expanded.insert(index) }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption.bold())
                        .foregroundStyle(.secondary).frame(width: 12)
                    Text(section.heading).font(.headline).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(open ? "Expanded" : "Collapsed")
            if let effect = section.effect { effectLabel(effect).padding(.leading, 20) }
            if open {
                ForEach(section.lines.indices, id: \.self) { i in
                    paragraph(section.lines[i]).padding(.leading, 20)
                    if article.id == .classifier && index == 0 && i == 0 {
                        ClassifierExperiment()
                    }
                }
            }
        }
    }

    private func paragraph(_ line: String) -> some View {
        let source = line.hasPrefix("- ") ? "•  " + String(line.dropFirst(2)) : line
        let content = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        return Text(content ?? AttributedString(source)).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    @ViewBuilder private func effectLabel(_ effect: SkywaveHelpArticle.Effect) -> some View {
        Group {
            switch effect {
            case .listen: Label("Keeps the dial in place", systemImage: "headphones")
            case .tune: Label("Can retune the receiver", systemImage: "dial.medium").foregroundStyle(.orange)
            case .save: Label("Saves data", systemImage: "tray.and.arrow.down")
            case .background: Label("Runs in the background", systemImage: "timer")
            case .model: Label("Machine learning", systemImage: "waveform.path.ecg")
            }
        }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
    }
}
