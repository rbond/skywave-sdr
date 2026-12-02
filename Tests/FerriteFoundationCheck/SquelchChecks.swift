import Foundation

@MainActor private final class SquelchWire: RadioByteTransport {
    var onEvent: ((RadioByteEvent) -> Void)?
    var frames: [FerriteFrame] = []
    var state = Fixtures.state
    var level = 4
    var screen = "Home"
    var wrongRow = false
    var ignoreAdjustment = false
    var interruptOnKnob = false
    var wrongIdentity = false
    var dropKnobReply = false
    var heldClose: (() -> Void)?
    var holdClose = false
    var monitor = false
    var ignoreRestore = false
    var pendingUI: [[UInt8]] = []
    var knobWrites: [FerriteFrame] { frames.filter { $0.type == 48 && $0.payload.first == 129 } }
    init() { state[1] = 1 }
    func connect() { onEvent?(.opened) }
    func disconnect(completion: @escaping () -> Void) { if holdClose { heldClose = completion } else { completion() } }
    func ui() -> String {
        let active = ["A","B","C"][Int(state[1])]
        let head = "screen \(screen) \"\(screen)\" title=\"\"\nstate frame=15 ago=2 dark=0 locked=0 active=\(active) keyed=- remote=0 mode=off fm=0 leave=0 theme=0\nbar lock=0 vox=0 call=\"PRIVATE\"\n"
        guard screen == "Quick" else { return head + "card \(active) active=1 state=\"\(monitor ? "MON" : "idle")\"\n" }
        return head + "row 1 \"Squelch\" \"\(level == 0 ? "0 (open)" : String(level))\"\(wrongRow ? "" : " sel")\n" +
            "row 2 \"Power\" \"Low\"\(wrongRow ? " sel" : "")\nrow 3 \"Mode\" \"FM\"\nrow 4 \"Tones\" \"Off\"\nrow 5 \"Offset\" \"Simplex\"\nrow 6 \"Step\" \"5 kHz\"\nrow 7 \"Watch\" \"Off\"\nrow 8 \"Channel\" \"\"\nrow 9 \"Battery save\" \"Off\"\nrow 0 \"More\" \">\"\n"
    }
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void) {
        var decoder = FerriteStreamDecoder(); let f = decoder.append(bytes)[0]
        frames.append(f); completion(true)
        let v: [UInt8] = [6] + Array("v0.9.8".utf8)
        let response: [UInt8]
        switch f.type {
        case 1: response = [0,1,240,1] + v + [1,2,1,1,0,0,0,0] // no optional line commands
        case 2: response = [0] + v + [0,0,0,0,0,0,0,0,0,1] + (wrongIdentity ? Array(21...32) : Array(1...12)) + [1,1]
        case 52: response = [0] + state
        case 22:
            precondition(f.payload.count == 1 || (f.payload.count == 2 && f.payload[1] == 64), "Squelch may select active slot but must never write tuning")
            if f.payload.count == 2, !(ignoreRestore && f.payload[0] == 2) { state[1] = f.payload[0] }
            let n = Int(f.payload[0]), at = 16+n*29
            response = [0,UInt8(n),state[1] == n ? 1:0] + Array(state[(at+1)...(at+2)]) + Array(state[(at+5)...(at+10)]) +
                [0,0,0,0,0,0,0,0,(state[at]&16 != 0 ? 2:0) | (state[at]&2 != 0 ? 4:0)]
        case 51:
            precondition(f.payload == [0], "Only standard UI page")
            let text = Array(ui().utf8)
            pendingUI = stride(from: 0, to: text.count, by: 90).map { Array(text[$0..<min($0+90,text.count)]) }
            response = [0,pendingUI.count > 1 ? 1:0] + pendingUI.removeFirst()
        case 50:
            precondition(f.payload.isEmpty && !pendingUI.isEmpty, "Bounded UI continuation")
            response = [0,pendingUI.count > 1 ? 1:0] + pendingUI.removeFirst()
        case 48:
            precondition(FerriteSquelchKey.allows(f.payload), "No PTT, arbitrary keys or held keys")
            if f.payload == [6,2] { screen = "Quick" }
            else if f.payload == [9,2] { screen = "Home" }
            else {
                if interruptOnKnob { screen = "Emergency" }
                if !ignoreAdjustment { level = (level+Int(Int8(bitPattern: f.payload[1]))).clamped(to: 0...9) }
                if dropKnobReply { return }
            }
            response = [0]
        default: preconditionFailure("Unexpected radio/settings/RF command")
        }
        onEvent?(.bytes(try! FerriteWire.encode(.init(type:f.type|128,sequence:f.sequence,payload:response))))
    }
}

@MainActor private final class SquelchRig {
    let wire = SquelchWire()
    let session: FerriteRadioSession
    let radioID = UUID()
    var controls = 0
    init(bluetooth: Bool = false, lifetime: TimeInterval = 60) {
        let endpoint = RadioEndpoint(id: bluetooth ? "ble:squelch" : "usb:squelch",kind:bluetooth ? .bluetoothLE : .usbSerial,label:"Test")
        session = FerriteRadioSession(endpoint:endpoint,transport:wire,requestTimeout:.milliseconds(60),pollInterval:.seconds(60),reviewLifetime:lifetime)
        session.tuningRadioID = { [radioID] in radioID }
        session.acquireTuningControl = { [weak self] _ in self?.controls += 1; return UUID() }
        session.releaseTuningControl = { [weak self] _ in self?.controls -= 1 }
        session.start()
    }
}

@MainActor func checkFerriteSquelch() async throws -> Int {
    var count = 0
    func check(_ condition: @autoclosure () -> Bool, _ why: String) { count += 1; precondition(condition(),why) }
    func reject(_ work: () async throws -> Void) async {
        do { try await work(); preconditionFailure("Unexpected squelch success") } catch { count += 1 }
    }
    for code in 0...255 {
        check(FerriteSquelchKey.allows([UInt8(code),2]) == [6,9,129].contains(code), "Unexpected short key accepted")
    }
    for n in [-10,-9,-1,0,1,9,10] { check(FerriteSquelchKey.allows([129,UInt8(bitPattern:Int8(n))]) == (n != 0 && abs(n) <= 9),"Knob range") }
    for bluetooth in [false,true] {
        let rig = SquelchRig(bluetooth:bluetooth); defer { rig.session.stop() }
        let before = rig.wire.state
        let reading = try await rig.session.readSquelch(slot:1)
        check(reading.level == 4 && rig.wire.knobWrites.isEmpty && rig.wire.screen == "Home", "Read changed squelch or left menu")
        check(rig.wire.frames.contains { $0.type == 50 } && rig.controls == 0,"Multipart UI or control release")
        check(!rig.session.hello!.supportsLineCommands,"Standard user firmware fixture advertises no CMD")
        let review = FerriteSquelchReview(reading:reading,level:0)
        try await rig.session.applySquelch(review)
        check(rig.wire.knobWrites.map(\.payload) == [[129,252]] && rig.wire.level == 0,"Exact signed level delta")
        check(rig.wire.state == before && rig.wire.screen == "Home" && rig.controls == 0,"Squelch retuned or retained menu/lease")
        await reject { try await rig.session.applySquelch(review) }
        check(rig.wire.knobWrites.count == 1,"Consumed adjustment repeated")
        let next = try await rig.session.readSquelch(slot:1)
        try await rig.session.applySquelch(.init(reading:next,level:9))
        check(rig.wire.level == 9 && rig.wire.knobWrites.last?.payload == [129,9],"Level-nine boundary")
    }
    for setting in 0..<7 {
        let rig = SquelchRig(); defer { rig.session.stop() }
        switch setting {
        case 0: rig.wire.state[45] |= 128
        case 1: rig.wire.state[45] |= 1;rig.wire.state[46] = 0;rig.wire.state[47] = 0
        case 2: rig.wire.state[45] |= 16
        case 3: rig.wire.state[45] |= 2
        case 4: rig.wire.state[2] |= 1
        case 5: rig.wire.state[2] |= 4
        default: rig.wire.screen = "Emergency"
        }
        await reject { _ = try await rig.session.readSquelch(slot:1) }
        check(!rig.wire.frames.contains { $0.type == 48 },"Blocked preflight sent keys")
    }
    for bluetooth in [false,true] {
        let rig = SquelchRig(bluetooth:bluetooth); defer { rig.session.stop() }
        rig.wire.state[1] = 2 // C may remain held by KISS; only B's VFO is edited.
        let original = rig.wire.state
        let reading = try await rig.session.readSquelch(slot:1)
        check(rig.wire.state == original && reading.fingerprint.activeSlot == 2,"Read failed to restore original APRS-active band")
        try await rig.session.applySquelch(.init(reading:reading,level:2))
        check(rig.wire.level == 2 && rig.wire.state == original && rig.wire.screen == "Home","Selected VFO squelch did not restore original active band/configuration")
        check(rig.wire.frames.filter { $0.type == 22 && $0.payload.count == 2 }.map(\.payload) == [[1,64],[2,64],[1,64],[2,64]],"Only temporary active-band selection may accompany squelch")
    }
    do {
        let rig = SquelchRig(); defer { rig.session.stop() }
        let reading = try await rig.session.readSquelch(slot:1)
        rig.wire.level = 6
        await reject { try await rig.session.applySquelch(.init(reading:reading,level:2)) }
        check(rig.wire.knobWrites.isEmpty && rig.wire.screen == "Home","Changed squelch overwritten or menu retained")
    }
    for invalidation in 0..<3 {
        let rig = SquelchRig(lifetime:invalidation == 0 ? 0.001:60); defer { rig.session.stop() }
        let reading = try await rig.session.readSquelch(slot:1)
        if invalidation == 0 { try await Task.sleep(for:.milliseconds(5)) }
        else if invalidation == 1 { rig.session.invalidateTuning() }
        else { rig.wire.wrongIdentity = true }
        await reject { try await rig.session.applySquelch(.init(reading:reading,level:1)) }
        check(rig.wire.knobWrites.isEmpty,"Expired/background/identity-changed write")
    }
    for failure in 0..<3 {
        let rig = SquelchRig(); defer { rig.session.stop() }
        let reading = try await rig.session.readSquelch(slot:1)
        if failure == 0 { rig.wire.ignoreAdjustment = true }
        else if failure == 1 { rig.wire.interruptOnKnob = true }
        else { rig.wire.dropKnobReply = true; rig.wire.holdClose = true }
        await reject { try await rig.session.applySquelch(.init(reading:reading,level:1)) }
        check(rig.wire.knobWrites.count == 1,"Uncertain adjustment retried")
        if failure == 1 { check(rig.wire.screen == "Emergency", "Cleanup pressed Back on an unexpected screen") }
        if failure == 2 { check(rig.controls == 1,"Uncertain transport released its physical lease early");rig.wire.heldClose?();check(rig.controls == 0,"Closed descriptor retained lease") }
    }
    do {
        let rig = SquelchRig();defer { rig.session.stop() };rig.wire.state[1] = 2
        let reading = try await rig.session.readSquelch(slot:1)
        rig.wire.ignoreRestore = true
        let start = rig.wire.frames.count
        await reject { try await rig.session.applySquelch(.init(reading:reading,level:2)) }
        check(rig.wire.level == 2 && rig.wire.state[1] == 1,"Failed restoration claimed success")
        check(rig.wire.frames.dropFirst(start).filter { $0.type == 22 && $0.payload.count == 2 }.map(\.payload) == [[1,64],[2,64]],"Restoration write automatically retried")
    }
    do {
        let rig = SquelchRig();defer { rig.session.stop() };rig.wire.monitor = true
        await reject { _ = try await rig.session.readSquelch(slot:1) }
        check(!rig.wire.frames.contains { $0.type == 48 || ($0.type == 22 && $0.payload.count > 1) },"Latched Monitor was changed by selection")
    }
    do {
        let rig = SquelchRig();defer { rig.session.stop() };rig.wire.wrongRow = true
        await reject { _ = try await rig.session.readSquelch(slot:1) }
        check(rig.wire.knobWrites.isEmpty && !rig.wire.frames.contains { $0.type == 48 && $0.payload == [9,2] },"Unexpected selected row got keys")
    }
    print("Ferrite squelch: \(count) checks passed; standard USB/BLE multipart UI, exact level-only keys, VFO/menu/identity guards, readback, stale/replay/uncertain handling and no RF.")
    return count
}

private extension Int { func clamped(to range: ClosedRange<Int>) -> Int { Swift.min(range.upperBound,Swift.max(range.lowerBound,self)) } }
