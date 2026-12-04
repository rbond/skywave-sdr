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
    var body: some View {
        NavigationStack {
            Form {
                Section("This recorded copy") {
                    Label(record.title, systemImage: "arrow.triangle.branch").font(.headline)
                    APRSReceiveSourceLabel(source: record.receivedVia)
                    LabeledContent("Recorded at", value: record.recordedAt.formatted(date: .abbreviated, time: .standard))
                    if record.isSample {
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
                Section(record.header.thirdParty ? "Outer frame header" : "Received header") {
                    route(record.header.outer)
                }
                if record.header.thirdParty {
                    Section("Embedded origin") {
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
                }
                Section("Matching retained copies") {
                    if let count = record.matchingCopies {
                        LabeledContent("Matching records", value: "\(count)")
                        Text("Matches the outer source, destination and stored payload text within ±30 seconds of this copy, ignoring path. Identical payloads can also be separate transmissions or retries; these counts do not prove one transmission or a complete route. The app's stored text is compared, not original RF bits.")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(record.variants) { variant in
                            VStack(alignment: .leading, spacing: 5) {
                                APRSReceiveSourceLabel(source: variant.receivedVia)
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
                Section("Reading the path") {
                    Text("* marks a used path entry (the AX.25 repeated/H bit, or TNC2 monitor notation). Some TNC2 displays star only the last used entry, so earlier entries can be implicit. Unstarred WIDE/TRACE aliases alone are requests.")
                    Text("Used addresses are not an exact physical hop count. Aliases, path rewriting, encapsulation and incomplete logs limit what can be established. A callsign or path marking is not authenticated transmitter identity.")
                    Link("APRS protocol reference · chapter 17", destination: URL(string: "https://www.aprs.org/doc/APRS101.PDF")!)
                    Link("APRS-IS gateway and q-construct details", destination: URL(string: "https://www.aprs-is.net/IGateDetails.aspx")!)
                }.font(.caption)
            }
            .formStyle(.grouped)
            .navigationTitle("Reception Inspector")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 580, idealWidth: 680, minHeight: 600)
        #endif
    }

    @ViewBuilder private func route(_ header: APRSRouteHeader) -> some View {
        let inspection = APRSRouteInspection(header)
        LabeledContent("Source", value: header.source)
        LabeledContent("Destination / tocall", value: header.destination)
        Text("The destination identifies the packet's application/address; it is not a digipeater or your receiving radio.")
            .font(.caption).foregroundStyle(.secondary)
        Text(header.text).font(.caption.monospaced()).textSelection(.enabled)
        if header.path.isEmpty { Text("No path entries in this header.").font(.callout) }
        ForEach(inspection.steps) { step in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("\(step.id + 1). \(step.raw)").font(.callout.monospaced()).textSelection(.enabled)
                    Spacer()
                    Text(step.use.rawValue).font(.caption.bold())
                }
                if step.alias { Text("Alias / path request. This does not identify a specific physical repeater.").font(.caption).foregroundStyle(.secondary) }
            }
        }
        if let last = inspection.lastUsed {
            LabeledContent("Last used path entry", value: last.raw)
            Text("\(inspection.used.count) entries in the used prefix; this is not a measured RF hop count.").font(.caption).foregroundStyle(.secondary)
        }
        if inspection.kind == .network || inspection.kind == .unknown {
            Text(inspection.explanation).font(.caption).foregroundStyle(.orange)
        }
    }
}
