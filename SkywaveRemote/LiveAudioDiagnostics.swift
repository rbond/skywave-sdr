import SwiftUI

/// Poll only this visible control. Audio delivery never waits for a UI update.
struct LiveAudioDiagnostics: View {
    let client: RemoteClient
    var inSheet = false
    @AppStorage("liveAudioDiagnosticsExpanded") private var disclosed = false
    @Environment(\.scenePhase) private var scene
    @State private var reading = RemoteAudioDiagnostics()

    private var expanded: Bool { inSheet || disclosed }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if inSheet {
                heading
            } else {
                Button {
                    disclosed.toggle()
                } label: {
                    heading
                }
                .buttonStyle(.plain)
                .accessibilityValue(disclosed ? "Expanded" : "Collapsed")
            }
            if expanded {
                LiveAudioReadings(reading: reading)
                    .padding(.bottom, 14)
            }
        }
        .padding(.horizontal, 14)
        .task(id: scene == .active ? (expanded ? 2 : 1) : 0) {
            // Collapsed rows only need the format, and never drive the desk.
            repeat {
                if let value = client.liveAudioDiagnostics() {
                    if expanded { reading = value }
                    else {
                        let summary = RemoteAudioDiagnostics(rate: value.rate, channelCount: value.channelCount)
                        if reading != summary { reading = summary }
                    }
                }
                guard scene == .active else { return }
                do { try await Task.sleep(for: .milliseconds(expanded ? 125 : 1000)) }
                catch { return }
            } while !Task.isCancelled
        }
    }

    private var heading: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                title.fixedSize()
                Spacer(minLength: 3)
                format.fixedSize()
            }
            VStack(alignment: .leading, spacing: 3) { title; format }
                .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var title: some View {
        HStack(spacing: 6) {
            if !inSheet {
                Image(systemName: disclosed ? "chevron.down" : "chevron.right")
                    .font(.caption2.bold()).foregroundStyle(PhoneLive.secondary).accessibilityHidden(true)
            }
            Text("Audio diagnostics").font(.footnote.weight(.semibold)).foregroundStyle(PhoneLive.text)
        }
    }

    private var format: some View {
        Text(reading.format).font(.caption.monospacedDigit()).foregroundStyle(PhoneLive.accent)
    }
}

struct LiveAudioReadings: View {
    let reading: RemoteAudioDiagnostics
    @Environment(\.dynamicTypeSize) private var type
    private var hasTiming: Bool { reading.packetAgeMS != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LiveAudioMeters(reading: reading)
            Text(help).font(.footnote).foregroundStyle(PhoneLive.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                row(hasTiming ? "Estimated playback delay" : "Local delay estimate", ms(reading.delayMS))
                row("Audio buffered", ms(reading.bufferedMS))
                row("Packets scheduled", reading.scheduled.formatted())
                if let missing = reading.missing { row("Missing packets", missing.formatted()) }
                row("Playback gaps", reading.gaps.formatted())
                row("Longest gap", ms(reading.longestGapMS))
                row("Buffer overruns", reading.overruns.formatted())
                if let age = reading.packetAgeMS { row("Latest packet age", ms(age)) }
                else { row("Last audio received", reading.lastArrivalMS.map { ms($0) + " ago" } ?? "—") }
                if !reading.output.isEmpty { row("Output", reading.output) }
            }
            Text(hasTiming
                 ? "Delay includes time from the Mac, buffered audio and output latency. Device clocks affect the estimate."
                 : "Local delay includes buffered audio and output latency. A Mac that sends packet timing can also include network delay.")
                .font(.caption).foregroundStyle(PhoneLive.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var help: String {
        if reading.volumeIsZero { return "iPhone volume is at zero. Use the volume buttons to raise it." }
        guard let level = reading.level else { return "Waiting for fresh audio. Check reception and the Mac connection." }
        if level.clipped || reading.rightLevel?.clipped == true { return "The input reached full scale in the last 3 seconds. The audio may be clipped before it reaches the phone’s EQ." }
        if max(level.decibels, reading.rightLevel?.decibels ?? -.infinity) < -70 { return "Incoming audio is quiet. Check the signal and squelch on the receiver." }
        if reading.quality == .buffering { return "Filling the playback buffer. Audio starts when enough samples arrive." }
        if reading.quality == .unsteady { return "A recent gap or dropped packet interrupted the stream. Check the network connection." }
        return "Levels are measured before EQ and volume. If you hear nothing, check the iPhone volume and output."
    }

    private func ms(_ value: Int?) -> String { value.map { $0.formatted() + " ms" } ?? "—" }

    private func row(_ name: String, _ value: String) -> some View {
        let stack = type >= .xxLarge
        let layout = stack ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                           : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            Text(name).font(.footnote).foregroundStyle(PhoneLive.secondary)
            if !stack { Spacer(minLength: 0) }
            Text(value).font(.system(.footnote, design: .monospaced, weight: .medium))
                .multilineTextAlignment(stack ? .leading : .trailing)
                .foregroundStyle(PhoneLive.text)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct LiveAudioMeters: View {
    let reading: RemoteAudioDiagnostics
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let layout = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                                     : AnyLayout(HStackLayout(spacing: 6))
        VStack(alignment: .leading, spacing: 9) {
            layout {
                Text("Incoming audio").font(.subheadline.weight(.semibold))
                if type < .xxLarge { Spacer(minLength: 0) }
                Text(reading.quality.rawValue).font(.caption.bold())
                    .foregroundStyle(reading.quality == .stable ? PhoneLive.mint : PhoneLive.amber)
            }
            if reading.channelCount == 2 {
                LiveAudioLevel(name: "Left", level: reading.level, scale: false)
                LiveAudioLevel(name: "Right", level: reading.rightLevel)
            } else {
                LiveAudioLevel(name: "Mono", level: reading.level)
            }
            HStack(spacing: 5) {
                Color.white.frame(width: 2, height: 11)
                Text("2 s peak hold").font(.caption2)
            }.foregroundStyle(PhoneLive.secondary)
        }
        .foregroundStyle(PhoneLive.text)
        .padding(12).background(PhoneLive.canvas, in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct LiveAudioLevel: View {
    let name: String
    let level: RemoteAudioDiagnostics.Level?
    var scale = true
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let layout = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                                     : AnyLayout(HStackLayout(spacing: 6))
        VStack(alignment: .leading, spacing: 3) {
            layout {
                Text(name).font(.caption.weight(.medium))
                if type < .xxLarge { Spacer(minLength: 0) }
                HStack(spacing: 5) {
                    if level?.clipped == true {
                        Text("CLIP").font(.caption2.bold())
                            .foregroundStyle(Color(red: 1, green: 0.75, blue: 0.75))
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(Color(red: 0.36, green: 0.13, blue: 0.16), in: RoundedRectangle(cornerRadius: 4))
                    }
                    Text(peakLabel).font(.system(.footnote, design: .monospaced, weight: .semibold))
                }.frame(minHeight: 20)
            }
            track
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) audio peak before EQ and volume")
        .accessibilityValue(voiceValue)
    }

    private var peakLabel: String {
        guard let level else { return "— dBFS" }
        return level.peak == 0 ? "Silent" : String(format: "%.1f dBFS", level.decibels)
    }

    private var voiceValue: String {
        guard let level else { return "No recent audio" }
        var value = peakLabel
        if level.heldDecibels >= -72 {
            value += String(format: ". Two-second peak %.1f dBFS", level.heldDecibels)
        }
        if level.clipped { value += ". Possible clipping in the last three seconds." }
        return value
    }

    private var track: some View {
        Canvas { context, size in
            let width = size.width
            let bar = CGRect(x: 0, y: 3, width: width, height: 12)
            let background = Path(roundedRect: bar, cornerRadius: 2)
            context.fill(background, with: .color(Color(red: 0.16, green: 0.22, blue: 0.29)))
            func x(_ db: Double) -> CGFloat { width * min(1, max(0, (db + 72) / 72)) }
            if let level {
                let stops: [Gradient.Stop] = [
                    .init(color: Color(red: 0.22, green: 0.73, blue: 0.69), location: 0),
                    .init(color: PhoneLive.mint, location: 60 / 72),
                    .init(color: PhoneLive.amber, location: 60 / 72),
                    .init(color: PhoneLive.amber, location: 69 / 72),
                    .init(color: Color(red: 1, green: 0.47, blue: 0.48), location: 69 / 72)
                ]
                var fill = context
                fill.clip(to: Path(CGRect(x: 0, y: 3, width: x(level.decibels), height: 12)))
                fill.fill(background, with: .linearGradient(Gradient(stops: stops), startPoint: .zero,
                                                           endPoint: CGPoint(x: width, y: 0)))
            }
            for index in 1..<36 {
                context.fill(Path(CGRect(x: width * CGFloat(index) / 36 - 1, y: 3, width: 2, height: 12)),
                             with: .color(PhoneLive.canvas))
            }
            if let held = level?.heldDecibels, held >= -72 {
                context.fill(Path(CGRect(x: min(width - 2, max(0, x(held) - 1)), y: 0, width: 2, height: 18)),
                             with: .color(.white))
            }
            guard scale else { return }
            for db in stride(from: -72, through: 0, by: 12) {
                let anchor: UnitPoint = db == -72 ? .leading : db == 0 ? .trailing : .center
                context.draw(Text(String(db)).font(.system(size: 10, design: .monospaced)).foregroundColor(PhoneLive.secondary),
                             at: CGPoint(x: x(Double(db)), y: 28), anchor: anchor)
            }
        }.frame(height: scale ? 36 : 18)
    }
}
