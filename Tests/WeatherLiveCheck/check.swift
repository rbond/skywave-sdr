import AVFoundation
import Foundation

@main
struct WeatherLiveCheck {
    static func main() async throws {
        let route = WeatherLiveAudio()
        route.append([-1, -1])
        let first = route.start()
        for value in 0..<100 {
            route.append([Float(value), Float(value)])
        }
        route.finish()
        route.append([-2, -2])
        var received: [Float] = []
        for await block in first { received.append(block[0]) }
        precondition(received == (4..<100).map { Float($0) }, "Audio should retain the newest blocks in order.")

        let second = route.start()
        route.append([0.5, 0.5])
        route.finish()
        var iterator = second.makeAsyncIterator()
        let block = await iterator.next()
        let end = await iterator.next()
        precondition(block == [0.5, 0.5] && end == nil, "Restart should only read fresh audio.")

        if #available(macOS 26.0, *) {
            let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                       channels: 1, interleaved: true)!
            let converter = try WeatherSpeechAudioConverter(output: output)
            let pair: [Float] = [0.5, -0.5]
            let stereo = Array(repeating: pair, count: 4_800).flatMap { $0 }
            var frameCounts: [Int] = []
            for _ in 0..<50 {
                guard let result = try converter.convert(stereo) else { fatalError("Missing converted audio.") }
                precondition(result.format == output)
                frameCounts.append(Int(result.frameLength))
                let mono = result.int16ChannelData![0]
                precondition(abs(Int(mono[320]) - 16_384) < 100)
            }
            precondition(abs(frameCounts.reduce(0, +) - 80_000) <= 320,
                         "Audio conversion lost frames across receiver blocks: \(frameCounts)")

            let mono = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
            let sameRate = try WeatherSpeechAudioConverter(output: mono)
            let direct = try sameRate.convert(stereo)
            precondition(direct?.frameLength == 4_800 && direct?.floatChannelData?[0][100] == 0.5)
        }
        print("PASS: live WX audio stays bounded, restarts cleanly, and converts 48 kHz SDR samples to mono speech input.")
    }
}
