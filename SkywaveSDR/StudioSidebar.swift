import SwiftUI

extension Notification.Name {
    static let studioFocusAppSearch = Notification.Name("Skywave.StudioFocusAppSearch")
}

/// This sidebar only launches windows. Receiver selection and station pins stay on the desk.
struct StudioSidebar: View {
    private enum Page: Equatable {
        case home, favorites, all
        case category(ReceiverAppCategory)
    }

    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @AppStorage(ReceiverAppFavorites.preferenceKey) private var favorites = ReceiverAppFavorites()
    @State private var page = Page.home
    @State private var query = ""
    @State private var selection: String?
    @FocusState private var searching: Bool

    private var hasQuery: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var results: [ReceiverApp] { ReceiverAppCatalog.search(query) }

    var body: some View {
        VStack(spacing: 0) {
            brand
            searchField
            Button { show(.home) } label: {
                rowLabel("Receiver Desk", symbol: "waveform")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(StudioDeskColors.highlight)
                    .frame(minHeight: 34)
            }
            .buttonStyle(RailButtonStyle(selected: true))
            .accessibilityAddTraits(.isSelected)
            .help("Return to the app library")

            if page != .home || hasQuery { backButton }
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        library
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 10)
                }
                .id(listTitle)
                .onChange(of: selection) { _, target in
                    if let target { scroll.scrollTo(target) }
                }
            }
            footer
        }
        .font(.system(size: 12.5, weight: .medium))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, 10)
        .background(StudioDeskColors.rail)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Skywave apps")
        .onReceive(NotificationCenter.default.publisher(for: .studioFocusAppSearch)) { _ in
            searching = true
        }
    }

    private var brand: some View {
        HStack(spacing: 7) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 29, height: 29)
                .background(LinearGradient(colors: [Color(red: 0.15, green: 0.32, blue: 0.46),
                                                    Color(red: 0.025, green: 0.085, blue: 0.15)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.16)))
                .accessibilityHidden(true)
            Text("Skywave").font(.system(size: 17.5, weight: .bold)).tracking(-0.55)
            Text("STUDIO").font(.system(size: 10, weight: .semibold)).tracking(0.65)
                .foregroundStyle(StudioDeskColors.secondary)
                .padding(.top, 3)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 7)
        .padding(.vertical, 14)
        .accessibilityElement(children: .combine)
    }

    private var searchField: some View {
        HStack(spacing: 5) {
            Button { searching = true } label: {
                Image(systemName: "magnifyingglass").frame(width: 17, height: 26)
            }
            .keyboardShortcut("k", modifiers: .command)
            .accessibilityLabel("Focus app search")
            .help("Search apps (⌘K)")
            TextField("Search apps", text: $query)
                .textFieldStyle(.plain)
                .foregroundStyle(.primary)
                .font(.system(size: 12.5))
                .focused($searching)
                .accessibilityLabel("Search all \(ReceiverAppCatalog.apps.count) apps")
                .accessibilityHint("Use the arrow keys to select a result and Return to open it.")
                .onChange(of: query) { _, _ in selection = results.first?.id }
                .onKeyPress(.downArrow) { moveSelection(1) }
                .onKeyPress(.upArrow) { moveSelection(-1) }
                .onSubmit {
                    if let app = results.first(where: { $0.id == selection }) ?? results.first {
                        openWindow(id: app.id)
                    }
                }
                .onExitCommand {
                    if query.isEmpty { searching = false } else { query = "" }
                }
            if !query.isEmpty {
                Button { query = ""; searching = true } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 20, height: 26)
                }
                .accessibilityLabel("Clear search")
                .help("Clear search (Esc)")
            } else {
                Text("⌘K").font(.system(size: 11, weight: .medium)).accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(StudioDeskColors.secondary)
        .padding(.horizontal, 7)
        .frame(height: 31)
        .background(StudioDeskColors.workArea.opacity(0.78), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .strokeBorder(searching ? StudioDeskColors.accent : StudioDeskColors.border)
            .allowsHitTesting(false))
        .padding(.horizontal, 2)
        .padding(.bottom, 11)
    }

    private func moveSelection(_ delta: Int) -> KeyPress.Result {
        let matches = results
        guard !matches.isEmpty else { return .ignored }
        let index = matches.firstIndex { $0.id == selection } ?? 0
        selection = matches[min(max(index + delta, 0), matches.count - 1)].id
        return .handled
    }

    private func show(_ destination: Page) {
        query = ""
        selection = nil
        searching = false
        page = destination
    }

    private var listTitle: String {
        if hasQuery { return results.count == 1 ? "1 result" : "\(results.count) results" }
        switch page {
        case .home: return ""
        case .favorites: return "Favorites"
        case .all: return "All Apps"
        case .category(let category): return category.displayTitle
        }
    }

    private var backButton: some View {
        Button { show(.home) } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold))
                Text(listTitle).font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .foregroundStyle(StudioDeskColors.highlight)
        }
        .buttonStyle(RailButtonStyle())
        .padding(.vertical, 6)
        .accessibilityLabel("Back to app library")
        .accessibilityValue(listTitle)
        .help("Back to app library")
    }

    @ViewBuilder private var library: some View {
        if hasQuery {
            if results.isEmpty {
                Text("No matching apps.").foregroundStyle(.secondary).padding(8)
            } else {
                ForEach(results) { app in appRow(app, selected: selection == app.id) }
            }
        } else {
            switch page {
            case .home: home
            case .category(let category):
                ForEach(category.apps) { app in appRow(app) }
            case .all:
                ForEach(ReceiverAppCatalog.categories) { category in
                    sectionTitle(category.displayTitle)
                    ForEach(category.apps) { app in appRow(app) }
                }
            case .favorites:
                favoriteEditor
            }
        }
    }

    private var home: some View {
        let saved = favorites.apps
        return VStack(alignment: .leading, spacing: 0) {
            sectionTitle("Favorites", action: saved.count > 4 ? "Edit (\(saved.count))" : "Edit") {
                show(.favorites)
            }
            if saved.isEmpty {
                addFavorites
            } else {
                ForEach(saved.prefix(4)) { app in
                    launch(app).contextMenu {
                        Button("Remove from Favorites") { favorites.toggle(app) }
                    }
                }
            }
            sectionTitle("Apps", action: "All \(ReceiverAppCatalog.apps.count)") { show(.all) }
            ForEach(ReceiverAppCatalog.categories) { category in
                Button { show(.category(category)) } label: {
                    HStack(spacing: 6) {
                        leadingSymbol(category.icon)
                        Text(category.displayTitle).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Text("\(category.apps.count)").font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(StudioDeskColors.secondary)
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 28)
                    .padding(.horizontal, 6)
                }
                .buttonStyle(RailButtonStyle())
                .accessibilityLabel(category.displayTitle)
                .accessibilityValue(category.apps.count == 1 ? "1 app" : "\(category.apps.count) apps")
            }
        }
    }

    private func sectionTitle(_ title: String, action: String? = nil,
                              perform: @escaping () -> Void = {}) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(StudioDeskColors.secondary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let action {
                Button(action, action: perform)
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(StudioDeskColors.highlight)
                    .accessibilityLabel(title == "Apps" ? "Browse all apps" : "Edit favorites")
            }
        }
        .frame(minHeight: 23)
        .padding(.horizontal, 7)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }

    private var addFavorites: some View {
        Button { show(.all) } label: {
            rowLabel("Add favorites", symbol: "plus.circle")
                .foregroundStyle(StudioDeskColors.highlight)
        }
        .buttonStyle(RailButtonStyle())
        .help("Star apps to add them to Favorites")
    }

    private var favoriteEditor: some View {
        let saved = favorites.apps
        return VStack(alignment: .leading, spacing: 3) {
            Text("The first four appear on the sidebar.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 7)
            ForEach(saved) { app in
                HStack(spacing: 0) {
                    launch(app, editing: true)
                    moveButton(app, up: true).disabled(app == saved.first)
                    moveButton(app, up: false).disabled(app == saved.last)
                    starButton(app)
                }
            }
            addFavorites
        }
    }

    private func moveButton(_ app: ReceiverApp, up: Bool) -> some View {
        let title = "Move \(app.title) \(up ? "up" : "down")"
        return Button { favorites.move(app, by: up ? -1 : 1) } label: {
            Image(systemName: up ? "chevron.up" : "chevron.down")
                .font(.system(size: 10, weight: .bold)).frame(width: 21, height: 28)
        }
        .buttonStyle(RailButtonStyle())
        .accessibilityLabel(title)
        .help(title)
    }

    private func starButton(_ app: ReceiverApp) -> some View {
        let saved = favorites.contains(app)
        let title = saved ? "Remove \(app.title) from favorites" : "Add \(app.title) to favorites"
        return Button { favorites.toggle(app) } label: {
            Image(systemName: saved ? "star.fill" : "star")
                .foregroundStyle(saved ? StudioDeskColors.highlight : StudioDeskColors.secondary)
                .frame(width: 25, height: 28)
        }
        .buttonStyle(RailButtonStyle())
        .accessibilityLabel(title)
        .help(title)
    }

    private func appRow(_ app: ReceiverApp, selected: Bool = false) -> some View {
        HStack(spacing: 1) {
            launch(app, selected: selected)
            starButton(app)
        }
        .frame(minHeight: 34)
    }

    private func launch(_ app: ReceiverApp, selected: Bool = false, editing: Bool = false) -> some View {
        Button { openWindow(id: app.id) } label: {
            HStack(spacing: 7) {
                if !editing {
                    ReceiverAppIcon(app: app).frame(width: 16)
                        .foregroundStyle(StudioDeskColors.secondary).accessibilityHidden(true)
                }
                Text(app.title).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 5)
            .padding(.leading, 6)
            .padding(.trailing, 3)
            .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
        }
        .buttonStyle(RailButtonStyle(selected: selected))
        .accessibilityLabel(app.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("Open \(app.title)")
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider().padding(.bottom, 6)
            if let remote = ReceiverAppCatalog.byID["iphone-remote"] { launch(remote) }
            if let setup = ReceiverAppCatalog.byID["receiver-setup"] { launch(setup) }
            Button { openSettings() } label: { rowLabel("Settings…", symbol: "gearshape") }
                .buttonStyle(RailButtonStyle())
        }
        .padding(.bottom, 8)
    }

    private func leadingSymbol(_ symbol: String) -> some View {
        Image(systemName: symbol).frame(width: 16)
            .foregroundStyle(StudioDeskColors.secondary).accessibilityHidden(true)
    }

    private func rowLabel(_ title: String, symbol: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).frame(width: 16).accessibilityHidden(true)
            Text(title)
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
    }
}

private struct RailButtonStyle: ButtonStyle {
    var selected = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let color = selected ? StudioDeskColors.accent : Color.primary
        return configuration.label
            .contentShape(Rectangle())
            .background(color.opacity(configuration.isPressed ? 0.18 : selected ? 0.14 : hovered ? 0.065 : 0),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .opacity(enabled ? 1 : 0.32)
            .onHover { hovered = $0 }
    }
}
