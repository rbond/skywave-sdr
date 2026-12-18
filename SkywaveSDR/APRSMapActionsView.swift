import SwiftUI

/// Keep the same action order and placement for each local radio transport.
struct APRSMapActionsView: View {
    var summary: String
    var showsSetup = true
    var setupDisabled = false
    var openTools: () -> Void
    var openSetup: () -> Void
    var openDiagnostics: () -> Void

    var body: some View {
        HStack {
            Text(summary).monospacedDigit()
            Spacer()
            Button("APRS Tools…", action: openTools)
            if showsSetup { Button("APRS Setup…", action: openSetup).disabled(setupDisabled) }
            Button("Diagnostics…", action: openDiagnostics)
        }.font(.caption)
    }
}

/// The same selected-station actions for every local APRS radio transport.
struct MacAPRSStationSelectionView: View {
    @Environment(\.studioMapDetail) private var studio
    let station: APRSStationHistory.Station
    let isFavorite: Bool
    var actionsEnabled = true
    var showsMessage = true
    var showsFavorite = true
    let inspect: () -> Void
    let toggleFavorite: () -> Void
    let message: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if studio { MapSelectionTitle(title: station.packet.station, symbol: "mappin.and.ellipse") }
            else { Text(station.packet.station).font(.headline) }
            APRSMapSymbolSummary(symbol: station.positionSymbol)
            APRSMapPositionSummary(positionAt: station.positionAt, lastPacketAt: station.packet.time,
                receivedVia: station.positionReceivedVia)
            APRSReceiveSourceLabel(source: station.packet.receivedVia)
            Text(station.packet.path.isEmpty ? "No relay path reported" : station.packet.path.joined(separator: " → "))
                .font(.caption.monospaced()).textSelection(.enabled)
            if let weather = station.weather {
                HStack {
                    if let value = weather.temperatureF { Label("\(value) °F", systemImage: "thermometer.medium") }
                    if let value = weather.humidity { Label("\(value)%", systemImage: "humidity") }
                    if let value = weather.windMPH { Label("\(value) mph", systemImage: "wind") }
                }.font(.caption)
            }
            actionStrip
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .mapSelectionBackground(studio)
    }

    private var actionStrip: some View {
        HStack(spacing: 3) {
            action("Inspect Reception", systemImage: "arrow.triangle.branch", perform: inspect)
                .help("Inspect this packet's reception path and input")
            if showsFavorite {
                Divider().frame(height: 12)
                action(isFavorite ? "Unfavorite" : "Favorite", systemImage: isFavorite ? "star.fill" : "star", perform: toggleFavorite)
                    .disabled(!actionsEnabled)
            }
            if showsMessage {
                Divider().frame(height: 12)
                action("Message", systemImage: "bubble", perform: message)
                    .disabled(!actionsEnabled || (try? APRSOutboundPacket.messageRecipient(station.packet.source)) == nil)
                    .help("Open a message to this station")
            }
        }
        .buttonStyle(MacAPRSStationActionStyle())
        .fixedSize(horizontal: true, vertical: true)
        .background(.quaternary.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.15))
                .allowsHitTesting(false)
        }
        .padding(.top, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Station actions")
    }

    private func action(_ title: String, systemImage: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 3) {
                Image(systemName: systemImage).accessibilityHidden(true)
                Text(title).lineLimit(1).fixedSize()
            }
            .font(.caption)
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .frame(minHeight: 16)
            .contentShape(Rectangle())
        }
    }
}

private struct MacAPRSStationActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ActionBody(configuration: configuration)
    }

    private struct ActionBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(isEnabled ? Color.accentColor : Color.secondary)
                .background(Color.accentColor.opacity(isEnabled ? (configuration.isPressed ? 0.2 : hovering ? 0.1 : 0) : 0))
                .onHover { hovering = $0 }
        }
    }
}
