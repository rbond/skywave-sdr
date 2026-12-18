import SwiftUI

/// The Bluetooth Desk observes the link already shared with the APRS map.
/// Opening this view and inspecting a packet issue no radio commands.
@MainActor struct StudioKenwoodPackets: View {
    @ObservedObject var link: BBLinkAPRSSession
    let openMap: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(link.packetSettings.map { "Last read · Band \($0.band == 0 ? "A" : "B")" } ?? "Frequency unread")
                            .font(StudioMetrics.caption).foregroundStyle(StudioDeskColors.secondary)
                        HStack(alignment: .firstTextBaseline) {
                            Text(link.packetSettings.map { PacketRadioSettings.mhz($0.selected.frequency) } ?? "—")
                                .font(.system(size: 34, weight: .semibold, design: .monospaced))
                            Text("MHz").foregroundStyle(.secondary)
                        }
                        HStack {
                            Text("KISS")
                            if let settings = link.packetSettings { Text("\(settings.bitsPerSecond) bps") }
                            Text(link.transmitEnabled ? "Reviewed send enabled" : "Receive only")
                        }.font(.callout).foregroundStyle(StudioDeskColors.secondary)
                    }
                    Spacer()
                    Button("Open APRS Map", systemImage: "map", action: openMap)
                        .buttonStyle(.borderedProminent)
                }
                if let settings = link.packetSettings {
                    Text("Read \(settings.readAt.formatted(date: .abbreviated, time: .standard)). Tuning is checked on request.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Use APRS Setup to read the connected radio’s packet frequency.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                StudioKenwoodPacketTraffic(retained: link.history.recent, radioID: link.physicalRadioID).equatable()
                Text(link.status).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                Text("The map and Desk share this packet connection. Choose Disconnect to end it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Mac history also contains USB records. Only count packets with known
/// Bluetooth provenance, scoped to the physical Kenwood when identified.
struct StudioKenwoodPacketWindow {
    let recent: [APRSPacket]
    let counts: [Int]
    let stations: Int
    let start: Date

    init(retained: [APRSPacket], radioID: UUID?, now: Date) {
        let start = now.addingTimeInterval(-APRSPacket.recentReceptionInterval)
        self.start = start
        recent = retained.filter { packet in
            guard let source = packet.receivedVia, source.kind == .kenwoodBluetooth else { return false }
            return (radioID == nil || source.radioID == radioID) && packet.time > start && packet.time <= now
        }
        stations = Set(recent.map(\.station)).count
        var bins = [Int](repeating: 0, count: APRSPacket.recentReceptionMinutes * 4)
        for packet in recent {
            let offset = Int(packet.time.timeIntervalSince(start) / 15)
            bins[min(offset, bins.count - 1)] += 1
        }
        counts = bins
    }
}

private struct StudioKenwoodPacketTraffic: View, Equatable {
    let retained: [APRSPacket]
    let radioID: UUID?
    @State private var inspection: APRSReceptionRecord?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.radioID == rhs.radioID && lhs.retained.elementsEqual(rhs.retained) { $0.id == $1.id }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { _ in
            let now = Date.now
            let traffic = StudioKenwoodPacketWindow(retained: retained, radioID: radioID, now: now)
            VStack(alignment: .leading, spacing: 12) {
                chart(traffic, now: now)
                packetList(traffic)
            }
        }
        .sheet(item: $inspection) { APRSReceptionInspectorView(record: $0) }
    }

    private func chart(_ traffic: StudioKenwoodPacketWindow, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                StudioSectionHeader(title: "Packet activity", symbol: "chart.bar.fill")
                Spacer()
                Text("Bluetooth · Last 10 minutes").foregroundStyle(StudioDeskColors.secondary)
            }
            HStack(spacing: 18) {
                metric(traffic.recent.count, "packets")
                metric(traffic.stations, "stations")
                Spacer(minLength: 0)
                if let newest = traffic.recent.first {
                    Text("Last heard \(newest.time.formatted(date: .omitted, time: .standard))")
                        .monospacedDigit().foregroundStyle(StudioDeskColors.secondary)
                }
            }
            let peak = traffic.counts.max() ?? 0
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(traffic.counts.indices, id: \.self) { index in
                    let count = traffic.counts[index]
                    RoundedRectangle(cornerRadius: 2)
                        .fill(count > 0 ? StudioDeskColors.accent : StudioDeskColors.border)
                        .frame(height: count == 0 ? 2 : max(4, 32 * CGFloat(count) / CGFloat(peak)))
                }
            }
            .frame(height: 32, alignment: .bottom)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Retained Bluetooth packets in the last ten minutes")
            .accessibilityValue("\(traffic.recent.count) packets, peak \(peak) in 15 seconds")
            HStack {
                Text(traffic.start.formatted(date: .omitted, time: .shortened))
                Spacer()
                Text("Retained packets · 15 s intervals")
                Spacer()
                Text(now.formatted(date: .omitted, time: .shortened))
            }.font(.caption).foregroundStyle(StudioDeskColors.secondary)
        }
        .font(.callout).studioPanel()
    }

    private func packetList(_ traffic: StudioKenwoodPacketWindow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recently heard").font(.headline)
            if traffic.recent.isEmpty {
                Text("No Bluetooth packets in this interval. APRS Tools includes earlier receptions.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(traffic.recent.prefix(8)) { packet in
                Divider()
                Button {
                    inspection = APRSReceptionRecord(packet: packet, recent: retained)
                } label: {
                    HStack(spacing: 10) {
                        APRSActivitySymbol(symbol: packet.symbol, packet: true)
                        Text(packet.source).fontWeight(.semibold)
                        Text(packet.body).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(packet.time.formatted(date: .omitted, time: .standard)).monospacedDigit()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Inspect reception from \(packet.source)")
            }
        }.frame(maxWidth: .infinity, alignment: .leading).studioPanel()
    }

    private func metric(_ count: Int, _ unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text("\(count)").font(.title2.weight(.semibold).monospacedDigit())
            Text(unit).foregroundStyle(StudioDeskColors.secondary)
        }.accessibilityElement(children: .combine)
    }
}
