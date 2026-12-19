import SwiftUI

struct APRSSymbolReferenceButton: View {
    @State private var showing = false

    var body: some View {
        Button("Symbol Reference", systemImage: "square.grid.3x3") { showing = true }
            .sheet(isPresented: $showing) { APRSSymbolReferenceView() }
    }
}

/// A reference for received symbol codes. Browsing never edits a station,
/// changes a beacon identity, connects a feed or writes to a radio.
struct APRSSymbolReferenceView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.studioMapDetail) private var studio
    @State private var table = APRSSymbol.Table.primary
    @State private var query = ""
    @State private var selection = "/>"
    @State private var overlay = ""
    @State private var showingLicenses = false
    @FocusState private var searching: Bool

    private var symbols: [APRSSymbol] {
        APRSSymbol.symbols(in: table).filter {
            query.isEmpty || $0.rawValue.localizedStandardContains(query) || $0.name.localizedStandardContains(query)
        }
    }
    private var selected: APRSSymbol? {
        guard let value = APRSSymbol(rawValue: selection) else { return nil }
        return overlay.isEmpty || value.table == .primary ? value : APRSSymbol(rawValue: overlay + value.character)
    }

    // The iOS search field stays in the native navigation bar. Keep all
    // preview controls with the grid so they can scroll on compact screens.
    private var desktopHeader: Bool {
        #if os(macOS)
        studio
        #else
        false
        #endif
    }

    var body: some View {
        Group {
            if desktopHeader {
                VStack(spacing: 0) {
                    StudioDetailHeader(title: "APRS Symbol Reference", symbol: "square.grid.3x3",
                                       subtitle: "Browse reported symbols and preview overlays.") { dismiss() }
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Button("Find symbol", systemImage: "magnifyingglass") { searching = true }
                                .labelStyle(.iconOnly).buttonStyle(.plain)
                                .keyboardShortcut("f", modifiers: .command)
                            TextField("Find a name or symbol code", text: $query)
                                .textFieldStyle(.roundedBorder).focused($searching)
                            if !query.isEmpty {
                                Button("Clear search", systemImage: "xmark.circle.fill") { query = ""; searching = true }
                                    .labelStyle(.iconOnly).buttonStyle(.plain)
                            }
                        }
                        controls
                    }
                    .studioDetailPanel(studio, padding: 10)
                    .padding(.horizontal, 14).padding(.top, 12)
                    catalog
                }
                .studioDetailCanvas(studio)
            } else {
                NavigationStack {
                    catalog
                        #if os(iOS)
                        .studioDetailPage("APRS Symbol Reference", symbol: "square.grid.3x3",
                                          subtitle: "Browse reported symbols and preview overlays")
                        #else
                        .navigationTitle("APRS Symbol Reference")
                        #endif
                        .searchable(text: $query, prompt: Text("Find a name or symbol code"))
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
                }
            }
        }
        .onChange(of: table) { _, table in selection = table == .primary ? "/>" : "\\&"; overlay = "" }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 620, minHeight: 520, idealHeight: 700)
        #endif
    }

    @ViewBuilder private var controls: some View {
        Picker("Symbol table", selection: $table) {
            ForEach(APRSSymbol.Table.allCases) { Text($0.label).tag($0) }
        }.pickerStyle(.segmented)
        if let selected {
            HStack(spacing: 12) {
                APRSStationMapIcon(symbol: selected.rawValue, isSelected: false)
                VStack(alignment: .leading, spacing: 4) {
                    Text(selected.name).font(.headline)
                    Text("\(selected.rawValue) · \(selected.table == .primary ? "Primary table" : "Alternate table")")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                    if let character = selected.overlay {
                        Text("Overlay \(character)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12).background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
        }
        if table == .alternate {
            Picker("Preview overlay", selection: $overlay) {
                Text("None").tag("")
                ForEach(Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ").map(String.init), id: \.self) {
                    Text($0).tag($0)
                }
            }.pickerStyle(.menu)
        }
    }

    private var catalog: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !desktopHeader { controls }
                Text("\(symbols.count) of 94 symbol slots · Reserved slots retain their code")
                    .font(.caption).foregroundStyle(.secondary)
                if symbols.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 78), spacing: 8)], spacing: 8) {
                        ForEach(symbols) { symbol in
                            Button {
                                selection = symbol.rawValue
                            } label: {
                                VStack(spacing: 5) {
                                    APRSStationMapIcon(symbol: symbol.rawValue, isSelected: selection == symbol.rawValue)
                                    Text(symbol.rawValue).font(.caption.monospaced())
                                    Text(symbol.name).font(.caption2).lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, minHeight: 82)
                                .padding(7)
                                .background(selection == symbol.rawValue ? Color.accentColor.opacity(0.12) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 9))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(symbol.accessibilityDescription)
                            .accessibilityAddTraits(selection == symbol.rawValue ? .isSelected : [])
                        }
                    }
                    .studioDetailPanel(studio, padding: 10)
                }
                attribution
            }.padding(studio ? 14 : 16)
        }
    }

    private var attribution: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Artwork: Heikki Hannikainen OH7LZB and contributors. Symbol descriptions: aprs.fi APRS symbol index.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Link("Artwork source", destination: URL(string: "https://github.com/hessu/aprs-symbols")!)
                Link("Description index", destination: URL(string: "https://github.com/hessu/aprs-symbol-index")!)
            }.font(.caption)
            DisclosureGroup("Copyright & licenses", isExpanded: $showingLicenses) {
                Text(APRSSymbolCatalog.credits).font(.caption).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }.font(.caption)
        }
    }
}
