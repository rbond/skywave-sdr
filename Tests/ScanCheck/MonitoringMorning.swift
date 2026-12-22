import Foundation

extension ScanChecks {
    @MainActor static func checkMonitoringMorning() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        func local(_ day: Int, _ hour: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
        }
        let frequency: UInt32 = 146_520_000
        let setup = DiscoverySetup(site: "Home", antenna: "VHF Yagi")
        let start = local(20, 21)
        var overnight = OvernightSession(start: start, deadline: local(21, 6), device: 0,
            receiver: "RTL-SDR", dial: frequency, mode: .amateurFM, keepAwake: false)
        overnight.receiverKey = "radio-one"
        overnight.setup = setup
        overnight.patrol = []
        overnight.waitingSeconds = 20
        overnight.through = start.addingTimeInterval(120)
        overnight.buckets = [OvernightBucket(start: start, covered: 80, missing: 20)]
        overnight.gapCount = 1
        overnight.clips = 1
        overnight.traces = 2
        overnight.signals[frequency] = OvernightSignal(frequency: frequency, duration: 28, appearances: 3, peak: 24)
        let archived = DiscoverySummary.archived([overnight])
        overnight.completion = "Timer finished"

        func session(_ name: String, _ time: Date, band: Bool, receiver: String) -> BackgroundMonitorRun {
            BackgroundMonitorRun(planID: UUID(), name: name, receiverID: receiver,
                receiverName: receiver == "radio-one" ? "RTL-SDR" : "SDRplay", setup: setup,
                isBandDiscovery: band, start: time, through: time.addingTimeInterval(100), completion: "Paused",
                covered: 80, checks: 23, total: 3, frequency: frequency, mode: .amateurFM,
                ranges: [], notify: false, recordAudio: !band, threshold: 12, gaps: 1)
        }
        var channels = session("North repeaters", local(21, 1), band: false, receiver: "radio-one")
        channels.startedBy = "Overnight"
        let first = channels.start
        func hit(_ hz: UInt32, _ count: Int, _ mode: ReceiverMode = .amateurFM) -> BackgroundMonitorHit {
            .init(frequency: hz, mode: mode, first: first, last: first.addingTimeInterval(10), peak: 26,
                  count: count, name: nil)
        }
        channels.signals = [hit(frequency, 4), hit(frequency, 1, .amateurAM), hit(146_760_000, 7)]
        var bands = session("Two meters", local(20, 23), band: true, receiver: "radio-two")
        bands.startedBy = "Band Patrol"
        var old = bands
        old.completion = "Interrupted · Last checkpoint"
        bands.completion = nil
        bands.signals = [hit(frequency, 18), hit(144_390_000, 2)]
        let nextDay = session("Quiet afternoon", local(21, 12), band: true, receiver: "radio-one")
        func clip(_ id: UUID?) -> TransmissionClip {
            TransmissionClip(id: UUID(), stationName: "Simplex", frequency: frequency, mode: .amateurFM,
                capturedAt: first, duration: 5, audioBytes: 240_000, monitorRunID: id)
        }
        let inbox = [clip(channels.id), clip(nil), clip(UUID())]
        func report(_ morning: String, _ radio: String? = nil) -> MonitoringMorning {
            MonitoringMorning(overnight: archived, active: [overnight], completed: [old, channels, nextDay],
                              live: [bands], inbox: inbox, morning: morning, receiver: radio)
        }
        let day = "2026-12-21"
        let joined = report(day)
        let summary = joined.summary
        precondition(joined.dates == ["2026-12-22", day] && joined.receiverNames.count == 2)
        precondition(summary.sessions == 3 && summary.receivers == 2 && summary.frequencies == 3)
        precondition(summary.elapsed == 300 && summary.covered == 240 && summary.coverage == 80)
        precondition(summary.interruptions == 3 && summary.clips == 2 && summary.traces == 2)
        precondition(summary.inboxCounts == [channels.id: 1])
        precondition(summary.monitored(bands: false).map(\.hit.count) == [7, 4, 1])
        precondition(Set(summary.monitored(bands: false).map(\.id)).count == 3)
        precondition(summary.monitored(bands: true, matching: "146.520").first?.hit.count == 18)
        precondition(summary.monitored(bands: false, matching: "north").count == 3)
        precondition(summary.monitored(bands: true, matching: "Yagi").count == 2)
        precondition(summary.ranked.count == 1 && summary.ranked.first?.signal.duration == 28)
        let text = summary.text
        precondition(text.contains("Checks with signal") && text.contains("Visits with signal") && text.contains("Observed"))
        precondition(text.contains("North repeaters") && text.contains("Band Patrol") && text.contains("Timer finished"))
        precondition(!text.contains("Interrupted") && !text.contains("Quiet afternoon") && !text.contains("radio-one"))
        let radio = report(day, "radio-two").summary
        precondition(radio.receivers == 1 && radio.sessions == 1 && radio.clips == 0 && radio.traces == 0)
        precondition(!radio.text.contains("North repeaters") && radio.text.contains("Two meters"))
        let quiet = report("", "radio-two")
        precondition(quiet.filter == nil && quiet.summary.sessions == 1 && quiet.summary.frequencies == 0)
        precondition(quiet.summary.text.contains("Quiet afternoon") && !quiet.summary.text.contains("Two meters"))
        print("PASS: shared noon-to-noon reports, current checkpoints, independent coverage, separate check and visit rankings, exact Inbox links and offline receiver filters")
    }
}
