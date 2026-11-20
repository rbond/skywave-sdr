import Darwin
import Foundation

@main struct KenwoodGPSChecks {
    static func sentence(_ body: String) -> String {
        "$" + body + String(format: "*%02X", body.utf8.reduce(UInt8(0), ^))
    }
    static func currentRMC(status: String = "A") -> String {
        let time = DateFormatter(); time.locale = Locale(identifier: "en_US_POSIX"); time.timeZone = TimeZone(secondsFromGMT: 0)
        time.dateFormat = "HHmmss"; let utc = time.string(from: Date())
        time.dateFormat = "ddMMyy"; let date = time.string(from: Date())
        return sentence("GPRMC,\(utc),\(status),4807.038,N,01131.000,E,0,0,\(date),,,A")
    }
    static func main() async throws {
        checkNMEA()
        try await checkGPSReads()
        try await checkCancellation()
        try await checkStream()
        await checkModel()
        if CommandLine.arguments.contains("--live-gps") {
            do { try await liveGPS() }
            catch { print("LIVE GPS FAILED:", error.localizedDescription); exit(1) }
        }
        if CommandLine.arguments.contains("--live-gnss") {
            do { try await liveGNSS() }
            catch { print("LIVE GNSS FAILED:", error.localizedDescription); exit(1) }
        }
    }
    static func checkNMEA() {
        let now = ISO8601DateFormatter().date(from: "2026-11-18T12:00:00Z")!
        let valid = "GPRMC,120000.00,A,4807.038,N,01131.000,E,0,0,181126,,,A"
        var decoder = KenwoodGPSDecoder(); decoder.consume(sentence(valid), now: now)
        precondition(abs(decoder.fix!.latitude - 48.1173) < 0.000001 && abs(decoder.fix!.longitude - 11.5166667) < 0.000001)
        precondition(decoder.fix!.latitudeText == "48.117300" && decoder.fix!.longitudeText == "11.516667")
        precondition(decoder.liveFix(now: now) != nil && decoder.liveFix(now: now.addingTimeInterval(9)) == nil)
        decoder.consume(sentence(valid), now: now.addingTimeInterval(60))
        precondition(decoder.fix != nil && decoder.liveFix(now: now.addingTimeInterval(60)) == nil, "Repeated old timestamps kept a live fix fresh")
        decoder.consume(sentence(valid.replacingOccurrences(of: ",N,", with: ",S,").replacingOccurrences(of: ",E,", with: ",W,")), now: now)
        precondition(decoder.fix!.latitude < 0 && decoder.fix!.longitude < 0)
        for body in [valid.replacingOccurrences(of: ",A,", with: ",V,"), valid.replacingOccurrences(of: "4807.038", with: "4860.000"),
                     valid.replacingOccurrences(of: "4807.038", with: "9000.001"), valid.replacingOccurrences(of: ",N,", with: ",E,"),
                     valid.replacingOccurrences(of: "181126", with: "171126"), valid.replacingOccurrences(of: "120000", with: "120030"),
                     valid.replacingOccurrences(of: "181126", with: "311126"), valid.replacingOccurrences(of: ",,,A", with: ",,,N")] {
            decoder.consume(sentence(body), now: now); precondition(decoder.fix == nil, "Invalid/stale fix accepted")
        }
        let gga = "GPGGA,120000,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,"
        decoder.consume(sentence(gga), now: now); precondition(decoder.fix != nil)
        for quality in ["0", "6", "7", "8"] {
            decoder.consume(sentence(gga.replacingOccurrences(of: ",1,08,", with: ",\(quality),08,")), now: now); precondition(decoder.fix == nil)
        }
        let midnight = ISO8601DateFormatter().date(from: "2026-11-19T00:00:05Z")!
        decoder.consume(sentence(gga.replacingOccurrences(of: "120000", with: "235959")), now: midnight)
        precondition(decoder.fix != nil && midnight.timeIntervalSince(decoder.fix!.timestamp) == 6)
        var invalid = KenwoodGPSDecoder()
        invalid.consume(sentence(valid).dropLast(2) + "ZZ", now: now)
        invalid.consume("$GPWPL,4807.038,N,01131.000,E,OTHER*00", now: now)
        invalid.consume(String(repeating: "x", count: 1_000), now: now)
        precondition(invalid.fix == nil)
        decoder.consume(sentence(valid.replacingOccurrences(of: "4807.038", with: "0000.000").replacingOccurrences(of: "01131.000", with: "00000.000")), now: now)
        precondition(decoder.fix?.latitude == 0 && decoder.fix?.longitude == 0)
        print("PASS: RMC/GGA checksum, UTC age and midnight rollover, hemisphere/bounds, invalid/no-fix/stale/manual/estimated rejection, and legitimate zero coordinates")
    }
    static func checkGPSReads() async throws {
        for mode in [0, 1, 2] {
            let radio = TestKenwoodTransport(); radio.mode = mode; radio.band = 1; radio.beacon = 2; radio.gpsSentence = currentRMC()
            let read = try await radio.session().readGPS(timeout: .milliseconds(100))
            precondition(read.fix != nil && read.settings.mode.rawValue == mode && radio.mode == mode && radio.band == 1 && radio.beacon == 2)
            precondition(radio.gpsMode == [1, 0] && radio.gpsSentences == [0, 0, 0, 1, 0, 0] && radio.closed)
            precondition(!radio.commands.contains { $0.hasPrefix("FQ 0,") || $0.hasPrefix("FQ 1,") || $0.hasPrefix("AS ") || $0.hasPrefix("PT ") })
        }
        let enabled = TestKenwoodTransport(); enabled.gpsMode = [1, 1]; enabled.gpsSentences[4] = 1; enabled.gpsSentence = currentRMC()
        let read = try await enabled.session().readGPS(timeout: .milliseconds(100))
        precondition(read.fix != nil && !enabled.commands.contains { $0.hasPrefix("GP ") || $0.hasPrefix("GS ") })
        let off = TestKenwoodTransport(); off.mode = 2; off.gpsMode = [0, 0]
        let disabled = try await off.session().readGPS(timeout: .milliseconds(100))
        precondition(disabled.fix == nil && disabled.note.contains("400") && off.mode == 2 && off.gpsMode == [0, 0])
        let noFix = TestKenwoodTransport(); noFix.mode = 2; noFix.gpsSentence = currentRMC(status: "V")
        let unavailable = try await noFix.session().readGPS(timeout: .milliseconds(100))
        precondition(unavailable.fix == nil && unavailable.note.contains("981") && noFix.mode == 2 && noFix.gpsMode == [1, 0] && noFix.gpsSentences == [0, 0, 0, 1, 0, 0])
        let failure = TestKenwoodTransport(); failure.mode = 2; failure.ignoreNextSet = "GP"
        do { _ = try await failure.session().readGPS(timeout: .milliseconds(100)); preconditionFailure("Ignored GPS output setting accepted") } catch {}
        precondition(failure.mode == 2 && failure.gpsMode == [1, 0] && failure.gpsSentences == [0, 0, 0, 1, 0, 0] && failure.closed)
        let unsupported = TestKenwoodTransport(); unsupported.mode = 2; unsupported.unsupported = ["GP"]
        let unknown = try await unsupported.session().readGPS(timeout: .milliseconds(100))
        precondition(unknown.fix == nil && unsupported.mode == 2 && unsupported.gpsMode == [1, 0])
        let unknownGS = TestKenwoodTransport(); unknownGS.unsupported = ["GS"]; unknownGS.gpsSentences[4] = 1; unknownGS.gpsSentence = currentRMC()
        let streamed = try await unknownGS.session().readGPS(timeout: .milliseconds(100))
        precondition(streamed.fix != nil && unknownGS.gpsMode == [1, 0] && !unknownGS.commands.contains { $0.hasPrefix("GS ") })
        print("PASS: GPS reads restore Off/APRS/KISS and output/sentence settings; no tuning/beacon writes; disabled, no-fix, unsupported and failed-verification paths preserve the radio")
    }
    static func checkCancellation() async throws {
        let radio = TestKenwoodTransport(); radio.mode = 2
        let task = Task.detached { try await radio.session().readGPS(timeout: .seconds(30)) }
        for _ in 0..<500 {
            if radio.lock.withLock({ radio.commands.contains("GP 1,1") }) { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        task.cancel()
        do { _ = try await task.value; preconditionFailure("Cancelled GPS read completed") } catch {}
        precondition(radio.lock.withLock { radio.mode == 2 && radio.gpsMode == [1, 0] && radio.gpsSentences == [0, 0, 0, 1, 0, 0] && radio.closed })
        print("PASS: cancellation restores temporary GPS outputs and KISS in an uncancelled cleanup task")
    }

    final class StreamSamples: @unchecked Sendable {
        let lock = NSLock()
        var hasFix = false
        var hasSky = false
        var count = 0
        var nmeaCount = 0
        func update(_ lines: [String], _ fix: KenwoodGPSFix?) {
            lock.withLock {
                precondition(lines.count <= 64)
                hasFix = hasFix || fix != nil
                hasSky = hasSky || lines.contains { $0.hasPrefix("$GPGSV,") }
                count += 1
                nmeaCount += lines.count
            }
        }
    }
    static func checkStream() async throws {
        for initial in [1, 2] {
        let radio = TestKenwoodTransport(); radio.mode = 2; radio.gpsSentence = TestKenwoodTransport.currentGPSReports
        radio.mode = initial
        let samples = StreamSamples()
        // Four NMEA sentences arrive three bytes at a time with a 1 ms read delay.
        // Allow a complete queued report before the command reply, including a lost first ID.
        let task = Task.detached { try await radio.session(timeout: .milliseconds(250)).monitorGPS { samples.update($0, $1) } }
        for _ in 0..<500 {
            if samples.lock.withLock({ samples.hasFix && samples.hasSky }) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        precondition(samples.lock.withLock { samples.hasFix && samples.hasSky && samples.count > 0 })
        if initial == 1 { radio.lock.withLock { radio.dropReplies["ID"] = 1 } }
        task.cancel()
        do { try await task.value; preconditionFailure("Monitor ignored cancellation") } catch {}
        precondition(radio.lock.withLock { radio.mode == initial && radio.gpsMode == [1, 0] && radio.gpsSentences == [0, 0, 0, 1, 0, 0] && radio.closed })
        if initial == 1 { precondition(!radio.commands.contains { $0.hasPrefix("TN ") }, "GPS streaming unnecessarily reset APRS mode") }
        }
        print("PASS: continuous GPS stream publishes bounded position/sky batches and restores all settings and KISS before releasing the USB port")
    }
    @MainActor static func checkModel() async {
        let port = SerialPacketPort(id: "test", name: "TH-D74", path: "/dev/test", isKenwood: true)
        let radio = TestKenwoodTransport(); radio.gpsSentence = currentRMC()
        let model = KenwoodGPSModel(discover: { [port] }, connect: { _, _ in radio }, timeout: .milliseconds(200))
        let read = await model.read(portID: port.id, baud: 9600)
        precondition(read?.fix != nil && !model.isBusy && model.status.contains("copied"))
        let absent = KenwoodGPSModel(discover: { [] }, connect: { _, _ in preconditionFailure("Opened absent device") })
        let missing = await absent.read(portID: port.id, baud: 9600)
        precondition(missing == nil && absent.status.contains("unchanged") && !absent.isBusy)
        let waitingRadio = TestKenwoodTransport()
        let waiting = KenwoodGPSModel(discover: { [port] }, connect: { _, _ in waitingRadio }, timeout: .seconds(30))
        let caller = Task { await waiting.read(portID: port.id, baud: 9600) }
        for _ in 0..<500 {
            if waitingRadio.lock.withLock({ waitingRadio.commands.contains("GP 1,1") }) { break }
            try? await Task.sleep(for: .milliseconds(2))
        }
        caller.cancel()
        let cancelled = await caller.value
        precondition(cancelled == nil && !waiting.isBusy && waitingRadio.gpsMode == [1, 0] && waitingRadio.closed)
        print("PASS: GPS model publishes results/status, releases the port and refuses an absent device")
    }
    static func liveGPS() async throws {
        guard let port = SerialPacketPort.discover().first(where: \.supportsKenwoodSetup) else { throw SerialPacketError.unavailable }
        let connection = try SerialPacketConnection(port: port, baud: 9600, allowWrites: true)
        let read = try await KenwoodControlSession(transport: connection).readGPS()
        print("LIVE GPS: model=\(read.settings.model), firmware=\(read.settings.firmware ?? "unknown"), original mode=\(read.settings.mode.label), fix available=\(read.fix != nil). Radio mode and output settings restored. Coordinates not logged.")
        print("LIVE GPS:", read.note)
    }

    static func liveGNSS() async throws {
        guard let port = SerialPacketPort.discover().first(where: \.supportsKenwoodSetup) else { throw SerialPacketError.unavailable }
        let samples = StreamSamples()
        let task = Task.detached {
            let connection = try SerialPacketConnection(port: port, baud: 9600, allowWrites: true)
            try await KenwoodControlSession(transport: connection).monitorGPS { samples.update($0, $1) }
        }
        try await Task.sleep(for: .seconds(10))
        task.cancel()
        do { try await task.value } catch is CancellationError {} catch { throw error }
        print(samples.lock.withLock { "LIVE GNSS: updates=\(samples.count), NMEA lines=\(samples.nmeaCount), GSV observed=\(samples.hasSky), valid fix observed=\(samples.hasFix). Original radio settings restored; coordinates not logged." })
    }
}
