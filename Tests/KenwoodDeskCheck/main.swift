import Darwin
import Foundation

final class DeskSamples: @unchecked Sendable {
 let lock = NSLock()
 var state: KenwoodDeskState?
 var updates = 0
 func update(_ value: KenwoodDeskState) { lock.withLock { state = value; updates += 1 } }
 func read() -> KenwoodDeskState? { lock.withLock { state } }
 func count() -> Int { lock.withLock { updates } }
}
@MainActor private final class AudioPermissionGate {
 var continuation: CheckedContinuation<Bool, Never>?
 func wait() async -> Bool { await withCheckedContinuation { continuation = $0 } }
}
@main struct KenwoodDeskChecks {
 static func wait(_ condition: () -> Bool) async throws {
  for _ in 0..<1500 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
  preconditionFailure("Timed out waiting for radio state")
 }
 static func main() async throws {
  if CommandLine.arguments.contains("--live-band-a-audio") { try await liveBandAAudio(); return }
  checkAudio()
  try await checkBattery()
  try await checkProtocol()
  try await checkDigitalTuning()
  try await checkReadbackRecovery()
  try await checkFailure()
  try await checkModel()
  try await checkModeSelection()
  try await checkShutdown()
  try await checkBandA()
  try await checkRedundantOff()
  try await checkPermissionCancellation()
  if CommandLine.arguments.contains("--live-read") {
   do { try await liveRead() } catch { print("LIVE RECEIVER FAILED:", error.localizedDescription); exit(1) }
  }
  if CommandLine.arguments.contains("--live-audio") {
   do { try await liveAudio() } catch { print("LIVE AUDIO FAILED:", error.localizedDescription); exit(1) }
  }
 }
 static func checkAudio() {
  let samples = (0..<2048).map { sin(2 * .pi * 1000 * Float($0) / 48000) * 0.5 }
  let spectrum = KenwoodDeskAudio.spectrum(samples)
  let peak = spectrum.indices.max { spectrum[$0] < spectrum[$1] }!
  precondition(abs(Double(peak) * 48000 / 2048 - 1000) < 30 && spectrum.allSatisfy(\.isFinite))
  let audio = KenwoodDeskAudio(); audio.receive(samples); audio.receive([.nan, .infinity, -.infinity, 0])
  precondition(audio.snapshot().frames == 2052 && audio.snapshot().level.isFinite)
  let queue = KenwoodDeskCommands()
  for value in 0..<100 { queue.send(.squelch(value % 6)); queue.send(.tune(145_000_000 + UInt32(value), .fm)) }
  var count = 0; while queue.next() != nil { count += 1 }; precondition(count == 2)
  print("PASS: mono AF FFT frequency/finite samples, audio frame accounting, and bounded coalesced controls")
 }
 static func checkBattery() async throws {
  for raw in 0...4 {
   let radio = TestKenwoodTransport(); radio.batteryLevel = raw
   let settings = try await radio.session().run(allowKISSExit: false)
   precondition(settings.battery?.level.rawValue == raw && settings.battery?.readAt != nil)
   var changedBattery = settings
   changedBattery.battery = nil
   precondition(settings == changedBattery, "Battery telemetry invalidated a settings preview")
   changedBattery.mode = .aprs
   precondition(settings != changedBattery, "Settings validation ignored a real radio change")
   precondition(!radio.commands.contains { $0.hasPrefix("BL ") })
  }
  for invalid in [true, false] {
   let radio = TestKenwoodTransport()
   if invalid { radio.batteryLevel = 99 } else { radio.unsupported.insert("BL") }
   let settings = try await radio.session().run(allowKISSExit: false)
   precondition(settings.battery == nil && settings.model == "TH-D74" && radio.closed)
  }
  let radio = TestKenwoodTransport(), values = DeskSamples(), commands = KenwoodDeskCommands()
  let task = Task.detached { try await radio.session().receiverDesk(commands: commands, batteryInterval: .milliseconds(20)) { values.update($0) } }
  try await wait { values.read()?.battery?.level == .full }
  radio.lock.withLock { radio.batteryLevel = 4 }
  try await wait { values.read()?.battery?.level == .charging }
  radio.lock.withLock { radio.unsupported.insert("BL") }
  try await wait { values.read()?.battery == nil }
  precondition(values.read()?.frequency == 433_000_000)
  task.cancel(); do { try await task.value; preconditionFailure() } catch {}
  precondition(radio.closed)
  print("PASS: battery states 0–4, unknown/unsupported replies, optional telemetry, settings-preview validation, periodic refresh and receive cleanup")
 }
 static func checkProtocol() async throws {
  for initial in [0, 1, 2] {
   let radio = TestKenwoodTransport(); radio.mode = initial; radio.band = 0; radio.memories[1] = 1; radio.modulations[1] = 2
   let commands = KenwoodDeskCommands(), samples = DeskSamples()
   let task = Task.detached { try await radio.session().receiverDesk(commands: commands) { samples.update($0) } }
   try await wait { samples.read() != nil }
   precondition(radio.lock.withLock { radio.mode == 0 && radio.controlBand == 1 && radio.dualBand == 1 && radio.ifOutput == 0 })
   commands.send(.vfo)
   try await wait { samples.read()?.memoryMode == 0 }
   precondition(samples.read()?.frequency == 146_520_000)
   commands.send(.tune(145_010_000, .usb)); commands.send(.squelch(1))
   try await wait { samples.read()?.frequency == 145_010_000 && samples.read()?.mode == 4 && samples.read()?.squelch == 1 }
   task.cancel(); do { try await task.value; preconditionFailure() } catch {}
   precondition(radio.lock.withLock { radio.mode == initial && radio.band == 0 && radio.controlBand == 0 && radio.dualBand == 0 && radio.memories[1] == 1 && radio.frequencies[1] == 433_000_000 && radio.modulations[1] == 2 && radio.vfoFrequencies[1] == 146_520_000 && radio.vfoModulations[1] == 0 && radio.squelches[1] == 3 && radio.closed })
   precondition(!radio.commands.contains { $0.hasPrefix("FQ 0,") || $0.hasPrefix("MD 0,") || $0.hasPrefix("PT ") || $0.hasPrefix("AS ") })
  }
  print("PASS: Off/APRS/KISS handoff, explicit VFO, verified tuning/mode/squelch, untouched Band A and saved memories, full restoration before port release")
 }
 static func checkDigitalTuning() async throws {
  for memory in [0, 1] {
   for initial in [0, 1, 2] {
    let radio = TestKenwoodTransport(); radio.mode = initial; radio.memories[1] = memory
    radio.modulations[1] = 2; radio.ifOutput = 1
    let q = KenwoodDeskCommands(), samples = DeskSamples()
    let task = Task.detached { try await radio.session().receiverDesk(commands: q, initialFrequency: 14_074_000) { samples.update($0) } }
    try await wait { samples.read() != nil }
    precondition(samples.read()?.frequency == 14_074_000 && samples.read()?.mode == 4 && samples.read()?.memoryMode == 0 && samples.read()?.squelch == 0)
    task.cancel(); do { try await task.value; preconditionFailure() } catch {}
    precondition(radio.mode == initial && radio.memories[1] == memory && radio.frequencies[1] == 433_000_000 && radio.modulations[1] == 2 && radio.ifOutput == 1 && radio.squelches[1] == 3 && radio.closed)
    if memory == 1 { precondition(radio.vfoFrequencies[1] == 146_520_000 && radio.vfoModulations[1] == 0) }
    precondition(!radio.commands.contains { $0.hasPrefix("FQ 0,") || $0.hasPrefix("MD 0,") || $0.hasPrefix("PT ") || $0.hasPrefix("AS ") })
   }
  }
  let radio = TestKenwoodTransport(); radio.mode = 2; radio.ignoreNextSet = "FQ"
  let samples = DeskSamples()
  do { try await radio.session().receiverDesk(commands: KenwoodDeskCommands(), initialFrequency: 14_074_000) { samples.update($0) }; preconditionFailure() } catch {}
  precondition(samples.read() == nil && radio.frequencies[1] == 433_000_000 && radio.mode == 2 && radio.closed)
  print("PASS: digital initial USB tuning, open squelch, VFO/memory and Off/APRS/KISS restoration; no unverified audio or Band A edits")
 }
 static func checkFailure() async throws {
  let radio = TestKenwoodTransport(); radio.mode = 2; radio.ignoreNextSet = "FQ"
  let commands = KenwoodDeskCommands(), samples = DeskSamples()
  let task = Task.detached { try await radio.session().receiverDesk(commands: commands) { samples.update($0) } }
  try await wait { samples.read() != nil }; commands.send(.tune(145_010_000, .fm))
  do { try await task.value; preconditionFailure("Unverified tuning accepted") } catch {}
  precondition(radio.mode == 2 && radio.frequencies[1] == 433_000_000 && radio.controlBand == 0 && radio.dualBand == 0 && radio.closed)
  let memory = TestKenwoodTransport(); memory.memories[1] = 1
  let q = KenwoodDeskCommands(), s = DeskSamples()
  let t = Task.detached { try await memory.session().receiverDesk(commands: q) { s.update($0) } }
  try await wait { s.read() != nil }; q.send(.tune(145_010_000, .fm))
  try await wait { s.read()?.frequency == 145_010_000 && s.read()?.memoryMode == 0 }
  t.cancel(); do { try await t.value; preconditionFailure() } catch {}
  precondition(memory.memories[1] == 1 && memory.frequencies[1] == 433_000_000 && memory.vfoFrequencies[1] == 146_520_000)
  let intermediate = TestKenwoodTransport(); intermediate.ifOutput = 1; intermediate.controlBand = 1; intermediate.dualBand = 1
  let ifSamples = DeskSamples(), ifCommands = KenwoodDeskCommands()
  let ifTask = Task.detached { try await intermediate.session().receiverDesk(commands: ifCommands) { ifSamples.update($0) } }
  try await wait { ifSamples.read() != nil }
  precondition(intermediate.lock.withLock { intermediate.ifOutput == 0 })
  ifTask.cancel(); do { try await ifTask.value; preconditionFailure() } catch {}
  precondition(intermediate.ifOutput == 1 && intermediate.controlBand == 1 && intermediate.dualBand == 1 && intermediate.closed)
  print("PASS: failed read-back restores the radio; explicit memory-channel tuning selects VFO and restores the original memory/hidden VFO")
 }
 static func checkBandA() async throws {
  for source in [0, 1, 2] {
   let radio = TestKenwoodTransport(); radio.mode = 2; radio.band = 1; radio.memories[0] = source
   radio.frequencies[0] = 146_520_000; radio.vfoFrequencies[0] = 145_000_000; radio.vfoModulations[0] = 6
   let original = try await radio.session().run()
   let q = KenwoodDeskCommands(), samples = DeskSamples()
   let task = Task.detached { try await radio.session().receiverDesk(commands: q, listeningBand: .a) { samples.update($0) } }
   try await wait { samples.read() != nil }
   precondition(samples.read()?.band == .a && samples.read()?.frequency == 146_520_000 && samples.read()?.memoryMode == source)
   precondition(radio.controlBand == 0 && radio.dualBand == 1 && radio.mode == 0)
   let before = radio.commands.count
   q.send(.tune(145_025_000, .nfm)); q.send(.squelch(1))
   try await wait { samples.read()?.frequency == 145_025_000 && samples.read()?.mode == 6 && samples.read()?.squelch == 1 }
   precondition(radio.frequencies[1] == original.bands[.b]?.frequency && radio.powers[0] == original.bands[.a]?.power?.rawValue)
   precondition(!radio.commands.dropFirst(before).contains { $0.hasPrefix("FQ 1,") || $0.hasPrefix("MD 1,") || $0.hasPrefix("PC ") })
   task.cancel(); do { try await task.value; preconditionFailure() } catch is CancellationError {} catch { throw error }
   let restored = try await radio.session().run(); precondition(restored == original)
  }
  for (frequency, mode) in [(UInt32(14_074_000), KenwoodReceiveMode.fm), (145_000_000, .usb), (200_000_000, .fm)] {
   let radio = TestKenwoodTransport(); let original = try await radio.session().run()
   let q = KenwoodDeskCommands()
   do {
    try await radio.session().receiverDesk(commands: q, initialFrequency: frequency, initialMode: mode, listeningBand: .a) { _ in preconditionFailure("Invalid Band A capture started") }
    preconditionFailure()
   } catch {}
   let restored = try await radio.session().run(); precondition(restored == original)
  }
  let radio = TestKenwoodTransport(); radio.mode = 2; radio.memories[0] = 2; radio.ignoreNextSet = "FQ"
  let original = try await radio.session().run()
  do { try await radio.session().receiverDesk(commands: KenwoodDeskCommands(), initialFrequency: 145_025_000, initialMode: .fm, listeningBand: .a) { _ in preconditionFailure("Unverified Band A audio") }; preconditionFailure() } catch {}
  let restored = try await radio.session().run(); precondition(restored == original)
  let changed = TestKenwoodTransport(), samples = DeskSamples()
  let baseline = try await changed.session().run()
  let task = Task.detached { try await changed.session().receiverDesk(commands: KenwoodDeskCommands(), listeningBand: .a) { samples.update($0) } }
  try await wait { samples.read() != nil }
  changed.lock.withLock { changed.controlBand = 1 }
  do { try await task.value; preconditionFailure("Band drift was ignored") } catch { precondition(error.localizedDescription.contains("listening band changed")) }
  let final = try await changed.session().run(); precondition(final == baseline)
  print("PASS: Band A unedited VFO/memory/Call listening, explicit NFM tune/squelch, other-band and power isolation, complete restore, range/mode rejection, failed tuning and band-drift cleanup")
 }
 static func checkRedundantOff() async throws {
  for band in KenwoodBand.allCases {
   let radio = TestKenwoodTransport(); radio.band = band.rawValue; radio.rejectsRedundantOff = true
   let original = try await radio.session().run(), samples = DeskSamples()
   let task = Task.detached { try await radio.session().receiverDesk(commands: KenwoodDeskCommands(), listeningBand: band) { samples.update($0) } }
   try await wait { samples.read() != nil }
   task.cancel(); do { try await task.value; preconditionFailure() } catch is CancellationError {} catch { throw error }
   let restored = try await radio.session().run(); precondition(restored == original)
   precondition(!radio.commands.contains("TN 0,\(band.rawValue)"))
  }
  print("PASS: firmware rejecting redundant TNC Off starts and restores both listening bands using matching read-back without a redundant write")
 }
 @MainActor static func checkPermissionCancellation() async throws {
  let port = SerialPacketPort(id: "permission-cancel", name: "TH-D74", path: "/dev/test", isKenwood: true)
  let device = KenwoodAudioDevice(id: "permission-cancel-audio", name: "QA", sampleRate: 48000)
  let gate = AudioPermissionGate()
  let model = KenwoodDeskModel(discover: { [port] }, audioDevices: { [device] },
   connect: { _, _ in preconditionFailure("Cancelled permission opened USB") }, permission: { await gate.wait() }, monitorAudio: false)
  let start = Task { await model.start(portID: port.id, audioID: device.id) }
  for _ in 0..<500 where gate.continuation == nil { try await Task.sleep(for: .milliseconds(2)) }
  precondition(model.authorizing && model.status.contains("permission") && model.receptionPhase == "Waiting for permission" && !model.receiving)
  await model.stopAndWait()
  precondition(!model.busy && !model.authorizing && model.receptionPhase == "Stopped" && KenwoodUseMonitor.shared.use(for: port.id) == nil)
  gate.continuation!.resume(returning: true); await start.value
  precondition(!model.busy && !model.listening)
  print("PASS: permission-wait status is explicit; Stop releases ownership immediately and a late permission result never opens the radio")
 }
 static func checkReadbackRecovery() async throws {
  for command in ["IO", "FQ 1", "MD 1", "VM 1"] {
   for missing in [1, 2] {
    let radio = TestKenwoodTransport(), samples = DeskSamples()
    let task = Task.detached { try await radio.session().receiverDesk(commands: KenwoodDeskCommands(), initialFrequency: 14_074_000) { samples.update($0) } }
    try await wait { samples.read() != nil }
    let count = samples.count()
    radio.lock.withLock { radio.dropReplies[command] = missing }
    try await wait { samples.count() > count + 2 && radio.lock.withLock { radio.dropReplies[command] == 0 } }
    precondition(samples.read()?.frequency == 14_074_000 && samples.read()?.mode == 4 && !radio.closed)
    task.cancel(); do { try await task.value; preconditionFailure() } catch is CancellationError {} catch { throw error }
    precondition(radio.closed && radio.frequencies[1] == 433_000_000 && radio.modulations[1] == 0)
   }
   let radio = TestKenwoodTransport(), samples = DeskSamples()
   let task = Task.detached { try await radio.session().receiverDesk(commands: KenwoodDeskCommands(), initialFrequency: 14_074_000) { samples.update($0) } }
   try await wait { samples.read() != nil }
   radio.lock.withLock { radio.dropReplies[command] = 3 }
   do { try await task.value; preconditionFailure("Persistent readback loss was ignored") }
   catch { precondition(error.localizedDescription.contains("3 read-only checks"), error.localizedDescription) }
   precondition(radio.closed && radio.frequencies[1] == 433_000_000 && radio.modulations[1] == 0)
  }
  print("PASS: one/two missing IO/FQ/MD/VM monitor replies recover without retuning; three missing replies stop with command-specific diagnostics and restore the radio")
  let radio = TestKenwoodTransport(), samples = DeskSamples()
  let task = Task.detached { try await radio.session().receiverDesk(commands: KenwoodDeskCommands(), initialFrequency: 14_074_000) { samples.update($0) } }
  try await wait { samples.read() != nil }
  radio.lock.withLock { radio.modulations[1] = 7 }
  try await wait { samples.read()?.mode == 7 }
  task.cancel(); do { try await task.value; preconditionFailure() } catch is CancellationError {} catch { throw error }
  precondition(radio.closed && radio.modulations[1] == 0)
  print("PASS: a valid changed mode outside the audio picker reaches the owner immediately instead of being treated as a missing reply")
 }
 @MainActor static func checkModel() async throws {
  let port = SerialPacketPort(id: "test", name: "TH-D74", path: "/dev/test", isKenwood: true)
  let device = KenwoodAudioDevice(id: "kenwood-audio", name: "ADC stream IN", sampleRate: 48000)
  let radio = TestKenwoodTransport(); radio.mode = 2
  let input = FakeDeskAudio()
  let model = KenwoodDeskModel(discover: { [port] }, audioDevices: { [device] }, connect: { _, _ in radio }, audioInput: { input }, permission: { true }, monitorAudio: false)
  await model.start(portID: port.id, audioID: device.id)
  for _ in 0..<1500 where !model.listening { try await Task.sleep(for: .milliseconds(5)) }
  precondition(model.listening && model.busy && input.deviceID == device.id)
  precondition(!model.receiving && model.receptionPhase == "Starting")
  precondition(model.receiverState?.frequency == 433_000_000, "Unedited Start retuned the radio")
  precondition(KenwoodBatteryMonitor.shared.readings[port.id]?.level == .full)
  precondition(KenwoodBandMonitor.shared.readings[port.id]?.bands[.a]?.power == .low)
  precondition(KenwoodBandMonitor.shared.readings[port.id]?.bands[.b]?.frequency == 433_000_000)
  model.refreshAudio(); precondition(model.audioState.frames > 0 && model.receiving && model.receptionPhase == "Receiving")
  precondition(KenwoodUseMonitor.shared.use(for: port.id)?.owner == .receiverDesk && KenwoodUseMonitor.shared.use(for: port.id)?.phase == .receiving)
  model.tune(frequency: "145.025", mode: .nfm)
  for _ in 0..<1000 where model.receiverState?.frequency != 145_025_000 { try await Task.sleep(for: .milliseconds(5)) }
  precondition(model.receiverState?.mode == 6)
  await model.stopAndWait()
  precondition(KenwoodBatteryMonitor.shared.readings[port.id]?.level == .full, "Stop discarded the last-read battery status")
  precondition(KenwoodUseMonitor.shared.use(for: port.id) == nil)
  precondition(KenwoodBandMonitor.shared.readings[port.id] == nil, "Temporary audio settings survived cleanup")
  precondition(!model.busy && !model.listening && input.stopped && radio.mode == 2 && radio.frequencies[1] == 433_000_000 && radio.closed)
  let denied = KenwoodDeskModel(discover: { [port] }, audioDevices: { [device] }, connect: { _, _ in preconditionFailure("Opened radio without audio permission") }, permission: { false }, monitorAudio: false)
  await denied.start(portID: port.id, audioID: device.id)
  precondition(denied.problem && !denied.busy && KenwoodUseMonitor.shared.use(for: port.id) == nil)
  let brokenRadio = TestKenwoodTransport(); brokenRadio.mode = 2
  let brokenInput = FakeDeskAudio(); brokenInput.shouldFail = true
  let broken = KenwoodDeskModel(discover: { [port] }, audioDevices: { [device] }, connect: { _, _ in brokenRadio }, audioInput: { brokenInput }, permission: { true }, monitorAudio: false)
  await broken.start(portID: port.id, audioID: device.id)
  for _ in 0..<1500 where broken.busy { try await Task.sleep(for: .milliseconds(5)) }
  precondition(broken.problem && !broken.busy && brokenRadio.mode == 2 && brokenRadio.closed && KenwoodUseMonitor.shared.use(for: port.id) == nil)
  print("PASS: receiver/audio lifecycle, exact input selection, no-speaker tests, permission refusal, and radio restoration after audio failure")
 }
 @MainActor static func checkModeSelection() async throws {
  @MainActor func waitForMode(_ condition: () -> Bool) async throws {
   for _ in 0..<1500 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
   preconditionFailure("Timed out waiting for mode selection")
  }
  let port = SerialPacketPort(id: "mode-test", name: "TH-D74", path: "/dev/test", isKenwood: true)
  let device = KenwoodAudioDevice(id: "mode-audio", name: "ADC stream IN", sampleRate: 48000)
  let radio = TestKenwoodTransport(); radio.mode = 2; radio.memories[1] = 1
  let input = FakeDeskAudio()
  let model = KenwoodDeskModel(discover: { [port] }, audioDevices: { [device] }, connect: { _, _ in radio },
                             audioInput: { input }, permission: { true }, monitorAudio: false)
  await model.start(portID: port.id, audioID: device.id, frequency: "128.125", mode: .am)
  try await waitForMode { model.listening }
  precondition(model.receiverState?.frequency == 128_125_000 && model.receiverState?.mode == 2 && model.receiverState?.memoryMode == 0)
  for mode in [KenwoodReceiveMode.fm, .nfm, .am] {
   model.changeMode(mode)
   try await waitForMode { model.receiverState?.mode == mode.rawValue }
   precondition(model.receiverState?.frequency == 128_125_000, "Mode selection changed the tuned frequency")
  }
  await model.stopAndWait()
  precondition(radio.lock.withLock { radio.mode == 2 && radio.memories[1] == 1 && radio.frequencies[1] == 433_000_000 && radio.modulations[1] == 0 && radio.frequencies[0] == 144_390_000 && radio.closed })
  for source in 0...3 {
   let memoryRadio = TestKenwoodTransport(); memoryRadio.mode = 2; memoryRadio.memories[1] = source
   let memoryModel = KenwoodDeskModel(discover: { [port] }, audioDevices: { [device] }, connect: { _, _ in memoryRadio },
                                    audioInput: { FakeDeskAudio() }, permission: { true }, monitorAudio: false)
   await memoryModel.start(portID: port.id, audioID: device.id)
   try await waitForMode { memoryModel.listening }
   precondition(memoryModel.receiverState?.memoryMode == source && memoryModel.receiverState?.frequency == 433_000_000)
   for mode in [KenwoodReceiveMode.am, .fm] {
    memoryModel.changeMode(mode)
    try await waitForMode { memoryModel.receiverState?.mode == mode.rawValue }
    precondition(memoryModel.receiverState?.memoryMode == 0 && memoryModel.receiverState?.frequency == 433_000_000)
   }
   await memoryModel.stopAndWait()
   precondition(memoryRadio.lock.withLock { memoryRadio.mode == 2 && memoryRadio.memories[1] == source &&
       memoryRadio.frequencies[1] == 433_000_000 && memoryRadio.modulations[1] == 0 &&
       (source == 0 || (memoryRadio.vfoFrequencies[1] == 146_520_000 && memoryRadio.vfoModulations[1] == 0)) && memoryRadio.closed })
  }
  let rejectedRadio = TestKenwoodTransport(); rejectedRadio.memories[1] = 1; rejectedRadio.ignoreNextSet = "VM"
  let rejected = KenwoodDeskModel(discover: { [port] }, audioDevices: { [device] }, connect: { _, _ in rejectedRadio },
                                 audioInput: { FakeDeskAudio() }, permission: { true }, monitorAudio: false)
  await rejected.start(portID: port.id, audioID: device.id)
  try await waitForMode { rejected.listening }
  rejected.changeMode(.am)
  try await waitForMode { !rejected.busy }
  precondition(rejected.problem && rejectedRadio.memories[1] == 1 && rejectedRadio.frequencies[1] == 433_000_000 &&
               !rejectedRadio.commands.contains("MD 1,2") && rejectedRadio.closed)
  let invalid = KenwoodDeskModel(discover: { [port] }, audioDevices: { [device] },
      connect: { _, _ in preconditionFailure("Invalid frequency opened the radio") },
      permission: { preconditionFailure("Invalid frequency requested audio permission") }, monitorAudio: false)
  await invalid.start(portID: port.id, audioID: device.id, frequency: "invalid", mode: .am)
  precondition(invalid.problem && !invalid.busy && KenwoodUseMonitor.shared.use(for: port.id) == nil)
  print("PASS: pre-Start AM selection, live FM/NFM/AM changes from VFO/memory/call sources preserve frequency and saved channels, rejected VFO changes prevent mode writes, invalid drafts never open USB, and Stop restores original source and KISS")
 }
 @MainActor static func checkShutdown() async throws {
  let port = SerialPacketPort(id: "shutdown-test", name: "TH-D74", path: "/dev/test", isKenwood: true)
  let device = KenwoodAudioDevice(id: "shutdown-audio", name: "ADC stream IN", sampleRate: 48000)
  let radio = TestKenwoodTransport(); radio.mode = 2
  let model = KenwoodDeskModel(discover: { [port] }, audioDevices: { [device] }, connect: { _, _ in radio },
                             audioInput: { FakeDeskAudio() }, permission: { true }, monitorAudio: false)
  await model.start(portID: port.id, audioID: device.id, initialFrequency: 162_550_000, initialMode: .nfm, useOwner: .noaaWeather)
  for _ in 0..<1500 where !model.listening { try await Task.sleep(for: .milliseconds(5)) }
  precondition(model.listening)
  precondition(radio.lock.withLock { radio.mode == 0 && radio.frequencies[1] == 162_550_000 && radio.modulations[1] == 6 })
  let monitor = KenwoodUseMonitor.shared
  let restored = await monitor.prepareForTermination(timeout: .seconds(5))
  precondition(restored)
  precondition(radio.lock.withLock { radio.mode == 2 && radio.closed && radio.frequencies[1] == 433_000_000 })
  precondition(!model.busy && monitor.uses.isEmpty)
  precondition(!monitor.begin(id: UUID(), portID: "late", owner: .setup), "Quit must block new radio sessions")
  monitor.cancelTermination()
  let blocked = KenwoodUseMonitor(), id = UUID()
  var stopped = false
  blocked.begin(id: id, portID: "blocked", owner: .setup, stop: { stopped = true })
  let completed = await blocked.prepareForTermination(timeout: .milliseconds(50))
  precondition(!completed)
  precondition(stopped && !blocked.isShuttingDown && blocked.uses.count == 1)
  blocked.end(id)
  print("PASS: quit awaits Kenwood NFM tuning and KISS restoration, blocks late sessions, and cancels quit on bounded timeout")
 }
 static func liveRead() async throws {
  guard let port = SerialPacketPort.discover().first(where: \.supportsKenwoodSetup) else { throw SerialPacketError.unavailable }
  let samples = DeskSamples(), commands = KenwoodDeskCommands()
  let task = Task.detached {
   let connection = try SerialPacketConnection(port: port, baud: 9600, allowWrites: true)
   try await KenwoodControlSession(transport: connection).receiverDesk(commands: commands) { samples.update($0) }
  }
  try await Task.sleep(for: .seconds(5)); task.cancel()
  do { try await task.value } catch is CancellationError {} catch { throw error }
  guard let state = samples.read() else { throw KenwoodControlError.message("No receiver state was read.") }
  print("LIVE: Band B read at \(KenwoodSetupDraft.mhz(state.frequency)) MHz, mode \(state.mode), VFO=\(state.memoryMode == 0); original radio settings restored. No tuning or RF transmission requested.")
 }
 @MainActor static func liveAudio() async throws {
  guard let port = SerialPacketPort.discover().first(where: \.supportsKenwoodSetup) else { throw SerialPacketError.unavailable }
  let devices = KenwoodAudioDevice.discover()
  guard devices.count == 1, let device = devices.first else { throw KenwoodControlError.message("Select a single connected Kenwood USB audio device for the probe.") }
  guard await KenwoodAudioDevice.requestPermission() else { throw KenwoodControlError.message("macOS audio-input permission was not granted; the radio was left unchanged.") }
  let input = KenwoodUSBInput(), meter = KenwoodDeskAudio()
  try input.start(device: device) { meter.receive($0) }
  try await Task.sleep(for: .seconds(2)); input.stop()
  guard meter.snapshot().frames > 0 else { throw KenwoodControlError.message("No samples arrived from the selected Kenwood USB input.") }
  print("LIVE AUDIO: exact Kenwood device selected, \(meter.snapshot().frames) mono samples received at 48 kHz. No audio played or saved.")
  let model = KenwoodDeskModel(permission: { true }, monitorAudio: false)
  await model.start(portID: port.id, audioID: device.id)
  for _ in 0..<150 where model.busy && model.audioState.frames < 48000 {
   try await Task.sleep(for: .milliseconds(100)); model.refreshAudio()
  }
  let frames = model.audioState.frames, state = model.receiverState
  await model.stopAndWait()
  guard frames > 0, !model.problem, let state else { throw KenwoodControlError.message(model.status) }
  print("LIVE RECEIVER: Band B \(KenwoodSetupDraft.mhz(state.frequency)) MHz, mode \(state.mode), USB audio frames=\(frames). Original radio settings restored; no tuning, RF transmission or recording requested.")
 }
 @MainActor static func liveBandAAudio() async throws {
  guard let port = SerialPacketPort.discover().first(where: \.supportsKenwoodSetup) else { throw SerialPacketError.unavailable }
  guard let device = KenwoodAudioDevice.discover().first, await KenwoodAudioDevice.requestPermission() else {
   throw KenwoodControlError.message("Kenwood audio input or permission unavailable; radio unchanged.")
  }
  func read() async throws -> KenwoodSettings {
   try await KenwoodControlSession(transport: SerialPacketConnection(port: port, baud: 9600, allowWrites: true)).run()
  }
  let original = try await read()
  if let issue = original.configurationProblem { throw KenwoodControlError.message(issue) }
  try RadioConfiguration(name: "Before Priority 4 Band A audio check", radioID: port.id, settings: original).encoded()
   .write(to: URL(fileURLWithPath: ".build/priority4-hardware-baseline.json"), options: .atomic)
  let model = KenwoodDeskModel(permission: { true }, monitorAudio: false)
  await model.start(portID: port.id, audioID: device.id, listeningBand: .a)
  for _ in 0..<300 where model.busy && !model.listening { try await Task.sleep(for: .milliseconds(100)) }
  if model.listening { model.squelch(0) }
  for _ in 0..<50 where model.busy {
   try await Task.sleep(for: .milliseconds(100)); model.refreshAudio()
  }
  let state = model.receiverState, frames = model.audioState.frames, peak = model.audioState.level
  let issue = model.problem ? model.status : nil
  await model.stopAndWait()
  let final = try await read()
  guard final == original else { throw KenwoodControlError.message("Physical radio differs from the saved baseline after Band A cleanup.") }
  print("LIVE RESTORE PASS: full A/B settings, hidden VFOs, Call/memory selection, power, display/routing and original TNC matched the saved baseline.")
  guard issue == nil, state?.band == .a, frames > 0 else { throw KenwoodControlError.message(issue ?? "No verified Band A audio samples arrived.") }
  print("LIVE BAND A AUDIO: \(frames) mono samples at 48 kHz; level \(peak); \(state!.frequency) Hz; mode \(state!.mode). Squelch opened temporarily. No audio played/saved, tuning or RF transmission requested.")
 }
}
