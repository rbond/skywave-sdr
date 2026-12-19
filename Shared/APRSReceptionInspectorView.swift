import SwiftUI

struct APRSInspectReceptionButton: View {
    let inspect: () -> Void

    var body: some View {
        Button("Inspect Reception", systemImage: "arrow.triangle.branch", action: inspect)
            .labelStyle(.titleAndIcon)
            .font(.caption)
            .buttonStyle(.borderless)
            .help("Inspect this packet's reception path and input")
    }
}

struct APRSReceiveSourceLabel: View {
    var source: APRSReceiveSource?
    var body: some View {
        Text(source?.receptionLabel ?? "Input not recorded in this saved packet")
            .font(.caption).foregroundStyle(.secondary)
    }
}

struct APRSReceiveGroupLabel: View {
    let group: APRSPacketGroup
    var body: some View {
        Text(group.sourceLabels.joined(separator: "; ") + (group.copies > 1 ? " · \(group.copies) matching receptions" : ""))
            .font(.caption).foregroundStyle(.secondary)
    }
}

struct APRSReceptionBadge: View {
    let header: APRSReceptionHeader
    private var route: APRSRouteInspection { APRSRouteInspection(header.outer) }
    var body: some View {
        Label(header.thirdParty ? "Third-party packet" : route.kind.rawValue,
              systemImage: header.thirdParty ? "shippingbox" : route.kind == .relayed ? "arrow.triangle.branch" : "antenna.radiowaves.left.and.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(header.thirdParty || route.kind == .network || route.kind == .unknown ? Color.orange : Color.secondary)
    }
}

/// Read-only facts and explicitly labeled inferences, shared by every input.
struct APRSReceptionInspectorView: View {
    let record: APRSReceptionRecord
    @Environment(\.dismiss) private var dismiss
    @Environment(\.studioMapDetail) private var studio

    var body: some View {
        #if os(macOS)
        Group {
            if studio { studioInspector }
            else { groupedInspector }
        }
        .frame(minWidth: 580, idealWidth: 680, minHeight: 600)
        #else
        groupedInspector
        #endif
    }

    private var groupedInspector: some View {
        NavigationStack {
            Form {
                Section("This recorded copy") {
                    Label(record.title, systemImage: "arrow.triangle.branch").font(.headline)
                    APRSReceiveSourceLabel(source: record.receivedVia)
                    LabeledContent("Recorded at", value: record.recordedAt.formatted(date: .abbreviated, time: .standard))
                    explanation
                }
                Section(record.header.thirdParty ? "Outer frame header" : "Received header") {
                    route(record.header.outer)
                }
                if record.header.thirdParty {
                    Section("Embedded origin") { embeddedOrigin }
                }
                Section("Matching retained copies") { matchingCopies }
                Section("Reading the path") { pathGuide }.font(.caption)
            }
            .formStyle(.grouped)
            #if os(iOS)
            .studioDetailPage("Reception Inspector", symbol: "arrow.triangle.branch",
                              subtitle: record.isSample ? "Sample packet" : "Recorded packet · \(record.header.outer.source)")
            #else
            .navigationTitle("Reception Inspector")
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    // Both layouts describe the same frozen observation, including the limits
    // on what can be inferred from path markings and matching packet text.
    @ViewBuilder private var explanation: some View {
        if studio && record.isSample {
            Label("This sample illustrates path markings. It does not establish RF reception.", systemImage: "info.circle")
        } else if record.isSample {
            Text("Sample preview. These path markings illustrate the format; no RF reception is established.")
                .foregroundStyle(.orange)
        } else if record.header.thirdParty {
            Text("The outer frame contains a third-party payload. Its frame source and embedded origin are different roles; receiving the outer frame does not prove the original station is within direct RF range.")
        } else {
            Text(APRSRouteInspection(record.header.outer).explanation)
        }
        Text("This inspects a recorded packet, not a live signal-strength or antenna-range measurement. Through Mac is an app connection and does not count as an RF digipeater.")
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private func input(_ source: APRSReceiveSource?) -> some View {
        if studio && record.isSample {
            Text(source.map { "Example input · \($0.label)" } ?? "Preview only")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            APRSReceiveSourceLabel(source: source)
        }
    }

    @ViewBuilder private var embeddedOrigin: some View {
        if let embedded = record.header.embedded {
            route(embedded)
            if record.header.nestedThirdParty {
                Text("Another encapsulation layer is present. Only the first embedded header is inspected.").font(.caption).foregroundStyle(.orange)
            }
        } else {
            Text("The embedded header could not be parsed within the supported bounds. No original-station route is inferred.")
                .foregroundStyle(.orange)
        }
    }

    @ViewBuilder private var matchingCopies: some View {
        if let count = record.matchingCopies {
            #if os(iOS)
            LabeledContent("Matching records", value: "\(count)")
            #else
            if !studio { LabeledContent("Matching records", value: "\(count)") }
            #endif
            Text("Matches the outer source, destination and stored payload text within ±30 seconds of this copy, ignoring path. Identical payloads can also be separate transmissions or retries; these counts do not prove one transmission or a complete route. The app's stored text is compared, not original RF bits.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(record.variants) { variant in
                #if os(macOS)
                if studio { Divider() }
                #endif
                VStack(alignment: .leading, spacing: 5) {
                    input(variant.receivedVia)
                    HStack {
                        Text(variant.path.isEmpty ? "Empty path" : variant.path.joined(separator: ","))
                            .font(.caption.monospaced()).textSelection(.enabled)
                        Spacer()
                        Text("\(variant.copies) retained").font(.caption)
                    }
                    Text("First \(variant.firstAt.formatted(date: .omitted, time: .standard)) · last \(variant.lastAt.formatted(date: .omitted, time: .standard))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if record.omittedVariants > 0 { Text("\(record.omittedVariants) additional path variants are not shown.").font(.caption) }
            Text("Only the latest 400 retained packets are compared; up to eight path variants are shown. Saved history may be incomplete and can span receivers, connections and frequencies; this is not a per-antenna reception test.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("Through Mac supplies header facts. Matching-copy counts stay on the Mac, where full retained payloads are available; they are not guessed from truncated packet previews.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var pathGuide: some View {
        Text("* marks a used path entry (the AX.25 repeated/H bit, or TNC2 monitor notation). Some TNC2 displays star only the last used entry, so earlier entries can be implicit. Unstarred WIDE/TRACE aliases alone are requests.")
        Text("Used addresses are not an exact physical hop count. Aliases, path rewriting, encapsulation and incomplete logs limit what can be established. A callsign or path marking is not authenticated transmitter identity.")
        Link("APRS protocol reference · chapter 17", destination: URL(string: "https://www.aprs.org/doc/APRS101.PDF")!)
        Link("APRS-IS gateway and q-construct details", destination: URL(string: "https://www.aprs-is.net/IGateDetails.aspx")!)
    }

    @ViewBuilder private func route(_ header: APRSRouteHeader) -> some View {
        let inspection = APRSRouteInspection(header)
        if studio {
            HStack(alignment: .top, spacing: 20) {
                address("Source", value: header.source)
                address("Destination / tocall", value: header.destination)
            }
        } else {
            LabeledContent("Source", value: header.source)
            LabeledContent("Destination / tocall", value: header.destination)
        }
        Text("The destination identifies the packet's application/address; it is not a digipeater or your receiving radio.")
            .font(.caption).foregroundStyle(.secondary)
        Text(header.text).font(.caption.monospaced()).textSelection(.enabled)
            #if os(macOS)
            .padding(studio ? 9 : 0)
            .frame(maxWidth: studio ? .infinity : nil, alignment: .leading)
            .background(studio ? StudioDeskColors.rail : Color.clear, in: RoundedRectangle(cornerRadius: 7))
            #endif
        if header.path.isEmpty { Text("No path entries in this header.").font(.callout) }
        ForEach(inspection.steps) { step in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("\(step.id + 1). \(step.raw)").font(.callout.monospaced()).textSelection(.enabled)
                    if studio && step.alias { Text("Alias").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    #if os(macOS)
                    if studio {
                        usage(step.use)
                    } else {
                        Text(step.use.rawValue).font(.caption.bold())
                    }
                    #else
                    Text(step.use.rawValue).font(.caption.bold())
                    #endif
                }
                if !studio && step.alias { Text("Alias / path request. This does not identify a specific physical repeater.").font(.caption).foregroundStyle(.secondary) }
            }
        }
        if studio && inspection.steps.contains(where: \.alias) {
            Text("Aliases request a route and do not identify a specific physical repeater.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if let last = inspection.lastUsed {
            if studio {
                HStack {
                    Text("Last used path entry")
                    Spacer()
                    Text(last.raw).font(.callout.monospaced().bold()).textSelection(.enabled)
                }
                Text("^[\(inspection.used.count) entry](inflect: true) in the used prefix. The actual RF hop count may differ.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                LabeledContent("Last used path entry", value: last.raw)
                Text("\(inspection.used.count) entries in the used prefix; this is not a measured RF hop count.").font(.caption).foregroundStyle(.secondary)
            }
        }
        // Standard Studio packets have this warning in the summary above.
        if inspection.kind == .network || inspection.kind == .unknown,
           !studio || record.isSample || record.header.thirdParty {
            Text(inspection.explanation).font(.caption).foregroundStyle(.orange)
        }
    }

    private func address(_ name: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.body.monospaced().weight(.semibold)).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

#if os(macOS)
private extension APRSReceptionInspectorView {
    var studioInspector: some View {
        let time = record.recordedAt.formatted(date: .abbreviated, time: .standard)
        let stamp = record.isSample ? "Sample · \(time)" : "Recorded \(time)"
        return VStack(spacing: 0) {
            StudioDetailHeader(title: "Reception Inspector", symbol: "arrow.triangle.branch",
                               subtitle: "\(record.header.outer.source) · \(stamp)",
                               onDone: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(record.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                                .foregroundStyle(StudioDeskColors.highlight)
                            Spacer()
                            input(record.receivedVia)
                        }
                        explanation
                    }
                    .studioDetailPanel(true, padding: 14)
                    VStack(alignment: .leading, spacing: 9) {
                        StudioSectionHeader(title: record.header.thirdParty ? "Outer frame header" : "Received header",
                                            symbol: "list.number")
                        route(record.header.outer)
                    }
                    .studioDetailPanel(true, padding: 14)
                    if record.header.thirdParty {
                        VStack(alignment: .leading, spacing: 9) {
                            StudioSectionHeader(title: "Embedded origin", symbol: "shippingbox")
                            embeddedOrigin
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .studioDetailPanel(true, padding: 14)
                    }
                    VStack(alignment: .leading, spacing: 9) {
                        if let count = record.matchingCopies {
                            StudioMapListHeader(title: "Matching retained copies", count: count, symbol: "doc.on.doc")
                        } else {
                            StudioSectionHeader(title: "Matching retained copies", symbol: "doc.on.doc")
                        }
                        matchingCopies
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .studioDetailPanel(true, padding: 14)
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 8) { pathGuide }
                            .font(.callout).padding(.top, 6)
                    } label: {
                        StudioSectionHeader(title: "Reading the path", symbol: "book")
                    }
                    .studioDetailPanel(true, padding: 14)
                }
                .padding(14)
            }
        }
        .frame(idealHeight: 720)
        .background(StudioDeskColors.workArea)
    }

    func usage(_ use: APRSRouteInspection.Use) -> some View {
        let symbol = switch use {
        case .marked: "checkmark.circle.fill"
        case .inferred: "circle.dashed"
        case .unused: "circle"
        case .directive: "signpost.right"
        case .network: "network"
        case .unknown: "questionmark.circle"
        }
        return Label(use.rawValue, systemImage: symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(use == .marked ? StudioDeskColors.highlight : StudioDeskColors.secondary)
            .fixedSize()
    }
}
#endif
