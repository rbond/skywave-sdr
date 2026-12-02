import SwiftUI

private let aprsMint = Color(red: 0.40, green: 0.97, blue: 0.71)
private let aprsCyan = Color(red: 0.34, green: 0.83, blue: 0.98)

struct APRSActivityCard: View {
    let state: APRSActivityState
    let stale: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: state.tuning == nil ? 12 : 7) {
            HStack(spacing: 10) {
                APRSActivityRadar(stale: stale).frame(width: 38, height: 38).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    ViewThatFits(in: .horizontal) {
                        heading("SKYWAVE · PACKET WATCH")
                        heading("SKYWAVE")
                    }
                    Text("APRS").font(.system(size: state.tuning == nil ? 26 : 24, weight: .bold, design: .rounded)).tracking(1.5)
                }
                Spacer(minLength: 4)
                APRSActivityBadge(state: state, stale: stale)
            }
            APRSActivityMetrics(state: state)
            if let tuning = state.tuning { APRSActivityTuningRow(tuning: tuning) }
            APRSActivityLastHeard(state: state, stale: stale)
        }
        .foregroundStyle(.white)
        .padding(14)
        .background {
            ZStack(alignment: .topTrailing) {
                LinearGradient(colors: [Color(red: 0.025, green: 0.075, blue: 0.12), Color(red: 0.02, green: 0.12, blue: 0.12)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Circle().stroke(aprsCyan.opacity(0.08), lineWidth: 18).frame(width: 160, height: 160).offset(x: 35, y: -65)
            }.clipped()
        }
    }
    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 9, weight: .bold, design: .rounded)).tracking(1.4)
            .foregroundStyle(aprsCyan).fixedSize()
    }
}

struct APRSActivityRadar: View {
    let stale: Bool
    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            ZStack {
                ForEach([0.95, 0.62, 0.30], id: \.self) { scale in
                    Circle().stroke((stale ? Color.orange : aprsCyan).opacity(0.35), lineWidth: 1)
                        .frame(width: size * scale, height: size * scale)
                }
                Rectangle().fill(aprsCyan.opacity(0.2)).frame(width: 1, height: size)
                Rectangle().fill(aprsCyan.opacity(0.2)).frame(width: size, height: 1)
                Circle().fill(stale ? .orange : aprsMint).frame(width: size * 0.13, height: size * 0.13)
                    .offset(x: size * 0.24, y: -size * 0.21)
                Circle().fill(stale ? .orange : aprsMint).frame(width: size * 0.10, height: size * 0.10)
                    .offset(x: -size * 0.23, y: size * 0.13)
            }.frame(width: proxy.size.width, height: proxy.size.height)
        }
    }
}

struct APRSActivityBadge: View {
    let state: APRSActivityState
    let stale: Bool
    private var color: Color { stale ? .orange : state.phase != .monitoring ? aprsCyan : aprsMint }
    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 5, height: 5)
                Text(stale ? "LAST STATUS" : state.phase == .configuring ? "SETUP" : state.phase == .checking ? "CHECKING" : "MONITORING")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
            }
            .foregroundStyle(color).padding(.horizontal, 7).padding(.vertical, 5)
            .background(color.opacity(0.12), in: Capsule())
            Text(stale ? "OPEN SKYWAVE" : state.phase == .configuring ? "RECEPTION PAUSED" : state.background ? "BACKGROUND RX" : state.adapter.hasPrefix("Radtel") ? "RADTEL BLE" : "B.B. LINK")
                .font(.system(size: 8, weight: .medium, design: .rounded)).tracking(0.8)
                .foregroundStyle(.white.opacity(0.65))
        }
        .accessibilityElement(children: .combine)
    }
}

struct APRSActivityMetrics: View {
    let state: APRSActivityState
    var body: some View {
        HStack(spacing: 18) {
            metric(state.stationLabel, label: "STATIONS", icon: "antenna.radiowaves.left.and.right", color: aprsMint)
            Rectangle().fill(.white.opacity(0.12)).frame(width: 1, height: 29)
            metric(state.packets.formatted(), label: "PACKETS", icon: "square.stack.3d.up", color: aprsCyan)
            Spacer(minLength: 0)
        }
    }
    private func metric(_ value: String, label: String, icon: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: state.tuning == nil ? 27 : 24, weight: .semibold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6).foregroundStyle(color)
            Label(label, systemImage: icon).font(.system(size: 8, weight: .bold, design: .rounded)).tracking(1)
                .foregroundStyle(.white.opacity(0.65)).lineLimit(1)
        }.accessibilityElement(children: .combine)
    }
}

struct APRSActivityLastHeard: View {
    let state: APRSActivityState
    let stale: Bool
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: stale ? "clock.badge.exclamationmark" : "point.3.connected.trianglepath.dotted")
                .foregroundStyle(stale ? .orange : aprsMint)
            if let source = state.lastSource, let date = state.lastPacketAt {
                Text("Last heard").foregroundStyle(.white.opacity(0.6))
                Text(source).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                Text(date, style: .relative).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            } else {
                Text("Waiting for the first packet").foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .font(.system(size: 10, design: .rounded))
        .accessibilityElement(children: .combine)
    }
}

struct APRSActivityCompact: View {
    let state: APRSActivityState
    let stale: Bool
    var body: some View {
        Group {
        if let tuning = state.tuning {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(tuning.compact).font(.system(size: 10, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text("MHz").font(.system(size: 8))
                }.fixedSize()
                VStack(alignment: .trailing, spacing: 0) {
                    Text(tuning.compact).font(.system(size: 10, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text("MHz").font(.system(size: 8))
                }.fixedSize()
                Text(tuning.band == 0 ? "A" : "B").font(.caption.bold())
            }
        } else { ViewThatFits(in: .horizontal) {
            HStack(spacing: 3) {
                Text(state.stationLabel).font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit()
                Image(systemName: "antenna.radiowaves.left.and.right").font(.system(size: 9))
            }.fixedSize()
            Text(state.stationLabel).font(.system(size: 11, weight: .bold, design: .rounded)).monospacedDigit().fixedSize()
        } }
        }
        .foregroundStyle(stale ? .orange : aprsMint)
        .accessibilityLabel((state.tuning.map { "APRS last-read band \($0.summary)" } ?? "APRS, \(state.stations) retained stations") + (stale ? ", status outdated" : ""))
    }
}

struct APRSActivityTuningRow: View {
    let tuning: APRSActivityState.Tuning
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark.shield").foregroundStyle(aprsCyan)
            Text("Last read · \(tuning.summary)").lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            Text(tuning.verifiedAt, style: .relative).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
        }.font(.system(size: 9, weight: .medium, design: .rounded)).foregroundStyle(aprsCyan)
    }
}
