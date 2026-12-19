import SwiftUI

enum TVTuning {
    static func mhz(_ hz: UInt32) -> String {
        String(format: "%.6f", Double(hz) / 1e6)
    }

    static func frequency(_ text: String, for radio: RemoteRadioStatus) -> UInt32? {
        let decimal = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard decimal.allSatisfy({ "0123456789.".contains($0) }), let value = Double(decimal), value.isFinite,
              value > 0, value <= 4294.967295 else { return nil }
        let hz = UInt32((value * 1e6).rounded())
        return hz > 0 && radio.minimumFrequency <= hz && hz <= radio.maximumFrequency ? hz : nil
    }
}

struct TVSpectrumView: View {
    @ObservedObject var client: TVClient
    private enum Sheet: String, Identifiable {
        case pins = "Station pins", tune = "Tune receiver"
        var id: Self { self }
    }
    @State private var sheet: Sheet?
    @State private var frequency = ""
    @State private var mode = ""
    @State private var editingReceiver: String?

    var body: some View {
        content.fullScreenCover(item: $sheet) { panel($0) }
    }

    @ViewBuilder private var content: some View {
        if let radio = client.radio {
            VStack(spacing: 22) {
                HStack(spacing: 22) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(radio.receiver).font(.system(size: 25, weight: .medium)).foregroundStyle(Color.tvMint)
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(TVTuning.mhz(radio.frequency)).font(.system(size: 51, weight: .semibold)).monospacedDigit()
                            Text("MHz   ·   \(radio.mode)").font(.system(size: 27)).foregroundStyle(.secondary)
                        }
                    }.lineLimit(1).minimumScaleFactor(0.7)
                    Spacer(minLength: 10)
                    TVListeningPicker(client: client)
                    TVChoiceButton(title: "Pins", icon: "pin.fill") {
                        editingReceiver = radio.selectedReceiverID
                        sheet = .pins
                    }.frame(width: 161).disabled(!radio.canControl)
                    TVChoiceButton(title: "Tune", icon: "dial.medium") {
                        editingReceiver = radio.selectedReceiverID
                        frequency = TVTuning.mhz(radio.frequency)
                        mode = radio.mode
                        sheet = .tune
                    }.frame(width: 177).disabled(!radio.canControl)
                    Button { client.setListening(!client.listening) } label: {
                        Label(client.listening ? "Mute TV" : "Listen", systemImage: client.listening ? "speaker.wave.2.fill" : "play.fill")
                    }.buttonStyle(TVButtonStyle(selected: client.listening))
                        .disabled(!client.listening && (!radio.running || !radio.canControl))
                }.buttonStyle(TVButtonStyle()).focusSection()

                if let frame = client.spectrum.frame {
                    TVSpectrumPlot(frame: frame, history: client.spectrum)
                } else {
                    let handheld = radio.receivers?.first { $0.id == radio.selectedReceiverID }?.kind == "kenwood"
                    VStack(spacing: 25) {
                        Image(systemName: "waveform.path.ecg").font(.system(size: 70)).foregroundStyle(Color.tvSky)
                        Text(handheld ? "Kenwood USB audio" : radio.running ? "Waiting for spectrum" : "Choose a listening frequency")
                            .font(.system(size: 46, weight: .bold))
                        Text(handheld ? "Select an SDR to see the RF spectrum and waterfall." :
                            "Select a free SDR, then use Pins or Tune. You can also tune that receiver from your Mac or iPhone.")
                            .font(.system(size: 28)).foregroundStyle(.secondary)
                        Text(radio.detail).font(.system(size: 26)).foregroundStyle(Color.tvMint).lineLimit(3)
                    }.multilineTextAlignment(.center).padding(55)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.tvPanel, in: RoundedRectangle(cornerRadius: 28))
                }
            }
        } else {
            ProgressView("Reading the receiver list…")
        }
    }

    @ViewBuilder private func panel(_ selected: Sheet) -> some View {
        TVPanel(title: selected.rawValue, close: { sheet = nil }) {
            if let current = client.radio, current.selectedReceiverID == editingReceiver {
                switch selected {
                case .pins:
                    Text("\(current.profile)   ·   \(current.pins.count) of \(current.pinCount) compatible pins on \(current.receiver)")
                    Text("Selecting a pin tunes the shared receiver on your Mac.").foregroundStyle(Color.tvSky)
                    if current.pins.isEmpty {
                        Text("Save a station on the Mac or choose a different receiver.")
                    } else {
                        TVChoiceList(count: current.pins.count) { range in
                            ForEach(range, id: \.self) { index in
                                let pin = current.pins[index]
                                TVChoiceRow(title: pin.name, detail: "\(TVTuning.mhz(pin.frequency)) MHz    \(pin.mode)",
                                            selected: current.frequency == pin.frequency && current.mode == pin.mode,
                                            enabled: current.canControl) {
                                    guard client.radio?.selectedReceiverID == editingReceiver else { return }
                                    client.tune(frequency: pin.frequency, mode: pin.mode)
                                    sheet = nil
                                }
                            }
                        }
                    }
                case .tune: tuning(current)
                }
            } else {
                Text("The receiver changed. Close this panel and choose a receiver again.")
            }
        }
    }

    private func tuning(_ current: RemoteRadioStatus) -> some View {
        let hz = TVTuning.frequency(frequency, for: current)
        return Group {
            Text("Tunes \(current.receiver) for everyone listening. Enter MHz between \(TVTuning.mhz(current.minimumFrequency)) and \(TVTuning.mhz(current.maximumFrequency)).")
            HStack(spacing: 24) {
                TextField("Frequency in MHz", text: $frequency)
                    .autocorrectionDisabled().frame(maxWidth: 510)
                ForEach([-1, 1], id: \.self) { sign in
                    Button("\(sign < 0 ? "−" : "+") \(current.step) Hz") {
                        let next = Int(hz ?? current.frequency) + sign * current.step
                        frequency = TVTuning.mhz(UInt32(clamping: min(Int(current.maximumFrequency), max(Int(current.minimumFrequency), next))))
                    }.buttonStyle(TVButtonStyle())
                }
                Spacer()
                Button("Tune \(mode)") {
                    if let hz, client.radio?.selectedReceiverID == editingReceiver {
                        client.tune(frequency: hz, mode: mode)
                        sheet = nil
                    }
                }.buttonStyle(TVButtonStyle(selected: true))
                    .disabled(hz == nil || !current.canControl || !current.modes.contains(mode))
            }
            Text("Mode").fontWeight(.semibold).foregroundStyle(Color.tvSky)
            TVChoiceList(count: current.modes.count, size: 4, startAt: current.modes.firstIndex(of: mode) ?? 0) { range in
                ForEach(current.modes[range], id: \.self) { option in
                    TVChoiceRow(title: option, selected: mode == option) { mode = option }
                }
            }
        }
    }
}

struct TVSpectrumPlot: View {
    let frame: RemoteSpectrumFrame
    let history: RemoteWaterfallHistory

    // Pixel values are the original half-dB bins. Colorize in Core Graphics
    // instead of expanding and recoloring every historical row on each redraw.
    private static let palette: CGColorSpace? = {
        let stops: [[Double]] = [[4,10,24], [18,29,78], [38,66,174], [36,179,239], [68,247,207], [253,221,109], [255,123,73], [255,250,238]]
        var colors: [UInt8] = []
        for bin in 0...255 {
            let level = min(7, max(0, (Double(bin) * 0.5 - 128 + 108) * 7 / 98))
            let i = min(Int(level), 6)
            for channel in 0..<3 {
                let low = stops[i][channel], high = stops[i+1][channel]
                colors.append(UInt8(clamping: Int(low + (high - low) * (level - Double(i)))))
            }
        }
        return colors.withUnsafeBufferPointer {
            CGColorSpace(indexedBaseSpace: CGColorSpaceCreateDeviceRGB(), last: 255, colorTable: $0.baseAddress!)
        }
    }()

    static func waterfall(_ history: RemoteWaterfallHistory) -> CGImage? {
        guard let width = history.frame?.levels.count, let palette else { return nil }
        var bytes = Data(capacity: width * history.depth)
        for row in history.rows { bytes.append(row) }
        bytes.append(Data(repeating: 0, count: width * (history.depth - history.rows.count)))
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(width: width, height: history.depth, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: palette, bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("RF spectrum").fontWeight(.semibold)
                Text("Relative dBFS").foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "Peak  %.1f dBFS     ·     Span  %.1f kHz", frame.powers.max() ?? -128, (frame.upperHz - frame.lowerHz) / 1000))
                    .monospacedDigit().foregroundStyle(Color.tvMint)
            }
            VStack(spacing: 0) {
                Canvas { context, size in
                    for mark in 0...5 {
                        let y = CGFloat(mark) / 5 * size.height
                        let line = Path { $0.move(to: .init(x: 0, y: y)); $0.addLine(to: .init(x: size.width, y: y)) }
                        context.stroke(line, with: .color(.white.opacity(0.15)), lineWidth: 1)
                    }
                    var trace = Path()
                    for (i, db) in frame.powers.enumerated() {
                        let x = (CGFloat(i) + 0.5) * size.width / CGFloat(frame.levels.count)
                        let point = CGPoint(x: x, y: min(1, -CGFloat(db) / 100) * size.height)
                        if i == 0 { trace.move(to: point) } else { trace.addLine(to: point) }
                    }
                    var area = trace
                    area.addLine(to: .init(x: size.width, y: size.height))
                    area.addLine(to: .init(x: 0, y: size.height))
                    area.closeSubpath()
                    context.fill(area, with: .linearGradient(Gradient(colors: [.tvMint.opacity(0.65), .tvSky.opacity(0.09)]),
                                                            startPoint: .zero, endPoint: .init(x: 0, y: size.height)))
                    context.stroke(trace, with: .color(.tvMint), lineWidth: 2.4)
                    for mark in 0...5 {
                        let y = min(size.height - 14, max(14, CGFloat(mark) * size.height / 5))
                        let box = CGRect(x: 2, y: y - 12, width: 55, height: 24)
                        context.fill(Path(roundedRect: box, cornerRadius: 5), with: .color(.tvInk.opacity(0.87)))
                        context.draw(Text("\(-20 * mark)").font(.system(size: 19, weight: .medium)).foregroundStyle(.white),
                                     at: .init(x: 8, y: y), anchor: .leading)
                    }
                }
                .frame(height: 228)
                Canvas { context, size in
                    for i in 0...6 {
                        let fraction = Double(i) / 6
                        let hz = frame.lowerHz + fraction * (frame.upperHz - frame.lowerHz)
                        let text = Text(String(format: "%.5f", hz / 1e6)).font(.system(size: 21, design: .monospaced))
                        context.draw(text, at: .init(x: size.width * fraction, y: size.height / 2),
                                     anchor: i == 0 ? .leading : i == 6 ? .trailing : .center)
                    }
                }.frame(height: 46)
                if let image = Self.waterfall(history) {
                    Image(decorative: image, scale: 1).resizable().interpolation(.none)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Color.tvPanel)
            .overlay {
                GeometryReader { proxy in
                    let fraction = (Double(frame.frequency) - frame.lowerHz) / (frame.upperHz - frame.lowerHz)
                    if (0...1).contains(fraction) {
                        VStack(spacing: 46) {
                            Rectangle().frame(height: 228)
                            Rectangle()
                        }.foregroundStyle(.orange.opacity(0.8)).frame(width: 2).offset(x: fraction * proxy.size.width)
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 20))
            HStack {
                Text("Waterfall   ·   Newest at top").fontWeight(.semibold)
                Spacer()
                Text("MHz   ·   Orange marks the tuned frequency").foregroundStyle(.secondary)
            }
        }.font(.system(size: 24))
    }
}
