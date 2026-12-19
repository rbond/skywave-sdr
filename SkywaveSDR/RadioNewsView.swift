import SwiftUI

struct RadioNewsView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    let source: RadioNewsSource
    var cached: (RadioNewsSource) -> RadioNewsSnapshot? = { RadioNewsSnapshot.cached(for: $0) }
    var fetch: (RadioNewsSource) async throws -> RadioNewsSnapshot = { try await RadioNewsSnapshot.fetch($0) }
    @State private var snapshot: RadioNewsSnapshot?
    @State private var loading = false
    @State private var failed = false
    @State private var query = ""

    private var visibleItems: [RadioNewsItem] {
        let items = snapshot?.items ?? []
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !search.isEmpty else { return items }
        return items.filter {
            $0.title.localizedStandardContains(search) || $0.excerpt.localizedStandardContains(search)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 10 : 14) {
            header
            if snapshot != nil {
                HStack {
                    TextField("Search headlines", text: $query, prompt: Text("Search headlines"))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 300)
                    Spacer()
                    if studio {
                        StudioMapMetric(title: visibleItems.count == 1 ? "headline" : "headlines",
                                        value: visibleItems.count, symbol: "newspaper")
                    } else {
                        Text("\(visibleItems.count) items").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
            if failed && snapshot != nil {
                Label("Refresh failed. Showing the last saved headlines.", systemImage: "wifi.exclamationmark")
                    .font(.callout).foregroundStyle(.secondary)
            }
            headlines
        }
        .padding(studio ? 14 : 20)
        .frame(minWidth: 510, minHeight: 470)
        .task {
            if snapshot == nil { snapshot = cached(source) }
            await refresh()
        }
        .studioToolWindow()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top) {
                if studio {
                    StudioToolHeading(title: source.title, symbol: source.icon, subtitle: source.publisher)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(source.title, systemImage: source.icon)
                            .font(.title.bold())
                            .foregroundStyle(.primary)
                            .accessibilityAddTraits(.isHeader)
                        Text(source.publisher).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 12)
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { await refresh() }
                }
                .disabled(loading)
            }
            HStack(spacing: 12) {
                Link(source.siteLabel, destination: source.siteURL)
                Link(source.feedName, destination: source.feedURL)
                Spacer()
                if let refreshed = snapshot?.refreshed {
                    Text("Updated \(refreshed.formatted(date: .abbreviated, time: .shortened))")
                        .foregroundStyle(.secondary)
                }
                if loading {
                    ProgressView().controlSize(.small).accessibilityLabel("Refreshing headlines")
                }
            }
            .font(.callout)
        }
        .padding(studio ? 10 : 15)
        .background { if !studio { RoundedRectangle(cornerRadius: 10).fill(.tint.opacity(0.09)) } }
        .studioToolPanel(studio, padding: 0)
    }

    @ViewBuilder private var headlines: some View {
        if snapshot == nil && failed {
            ContentUnavailableView {
                Label("Headlines Unavailable", systemImage: "newspaper")
            } description: {
                Text("Skywave couldn’t load \(source.feedName). Refresh to try again or visit the publisher.")
            }
        } else if snapshot == nil {
            ProgressView("Loading headlines…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if visibleItems.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(visibleItems) { item in
                        headline(item)
                    }
                }
            }
        }
    }

    private func headline(_ item: RadioNewsItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let date = item.published {
                Text(date.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Link(destination: item.url) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(item.title).font(.headline)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "arrow.up.right")
                        .font(.caption)
                        .accessibilityHidden(true)
                }
            }
            .tint(studio ? StudioDeskColors.highlight : nil)
            if !item.excerpt.isEmpty {
                Text(item.excerpt)
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioInsetBackground(studio, opacity: 0.24, radius: 8)
    }

    @MainActor private func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            snapshot = try await fetch(source)
            failed = false
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
