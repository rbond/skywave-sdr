import Foundation
import Combine
import PDFKit

@MainActor final class AuxiliaryGuideReader: ObservableObject {
    struct Section: Identifiable {
        var title: String
        var page: Int
        var depth: Int
        var id: Int
    }
    let view = PDFView()
    @Published private(set) var page = 0
    @Published private(set) var contents: [Section] = []
    private var observer: NSObjectProtocol?
    private var pageChanged: ((Int) -> Void)?
    private var pendingSave: Task<Void, Never>?

    init() {
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .windowBackgroundColor
        view.minScaleFactor = 0.1; view.maxScaleFactor = 8
        observer = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.didChangePage() }
        }
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) }; pendingSave?.cancel() }
    func configure(document: PDFDocument, start: Int, pageChanged: @escaping (Int) -> Void) {
        self.pageChanged = pageChanged
        guard view.document !== document else { return }
        pendingSave?.cancel()
        view.document = document; view.autoScales = true
        let initialPage = max(0, min(document.pageCount - 1, start))
        if let destination = document.page(at: initialPage) { view.go(to: destination) }
        var entries: [Section] = []
        func collect(_ node: PDFOutline, depth: Int) {
            guard depth < 20, entries.count < 500 else { return }
            for index in 0..<min(node.numberOfChildren, 500) {
                guard entries.count < 500, let child = node.child(at: index) else { break }
                let destination = child.destination ?? (child.action as? PDFActionGoTo)?.destination
                if let target = destination?.page {
                    let page = document.index(for: target)
                    if (0..<document.pageCount).contains(page), let title = child.label, !title.isEmpty {
                        entries.append(.init(title: String(title.prefix(200)), page: page, depth: depth, id: entries.count))
                    }
                }
                collect(child, depth: depth + 1)
            }
        }
        if let root = document.outlineRoot { collect(root, depth: 0) }
        Task { @MainActor [weak self] in
            guard let self, view.document === document else { return }
            page = initialPage; contents = entries
        }
    }
    func go(to page: Int, query: String? = nil) {
        guard let document = view.document, (0..<document.pageCount).contains(page), let target = document.page(at: page) else { return }
        view.go(to: target)
        if let query, let text = target.string, let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]),
           let selection = target.selection(for: NSRange(range, in: text)) {
            view.setCurrentSelection(selection, animate: true); view.go(to: selection)
        } else { view.clearSelection() }
        didChangePage()
    }
    func flush() { pendingSave?.cancel(); pageChanged?(page) }
    private func didChangePage() {
        guard let document = view.document, let current = view.currentPage else { return }
        let index = document.index(for: current)
        guard (0..<document.pageCount).contains(index) else { return }
        page = index; pendingSave?.cancel()
        let callback = pageChanged
        pendingSave = Task {
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { callback?(index) }
        }
    }
}
