import AppKit
import AVFoundation
import Darwin
import SwiftUI
@testable import SkywaveSDR

private let outputDirectory = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().resolvingSymlinksInPath()

@MainActor private final class AudioRadio: RadioByteTransport {
    var onEvent: ((RadioByteEvent) -> Void)?
    var frames: [FerriteFrame] = []
    var rates: [Int] = []
    var opens = 0
    var failRate = false
    var holdRate = false
    var ratePending: ((Bool) -> Void)?
    var supportsAudio = true
    var holdClose = false
    var closePending: (() -> Void)?
    var audio = false
    var squelchLevel = 4
    var screen = "Home"
    var interleaveAudio = false
    var nextInterleaved: UInt16 = 1
    var state: [UInt8] = {
        let hex = "01020061a41f01000000000000000000" +
            "010000000038f8dd00000000804c4f43414c0000000000000000000000" +
            "00ffffffff6cb0a4020001008042000000000000000000000000000000" +
            "50ffffffff5852dc000000008041505253000000000000000000000000"
        return stride(from:0,to:hex.count,by:2).map { i in
            let p=hex.index(hex.startIndex,offsetBy:i);return UInt8(hex[p..<hex.index(p,offsetBy:2)],radix:16)!
        }
    }()
    var tuningWrites: [FerriteFrame] { frames.filter { $0.type == 22 && $0.payload.count > 1 && $0.payload[1] == 0x23 } }
    func connect() { opens += 1; onEvent?(.opened) }
    func disconnect(completion: @escaping () -> Void) { if holdClose { closePending=completion } else { completion() } }
    func changeCableBaud(_ rate: Int, completion: @escaping (Bool) -> Void) {
        rates.append(rate)
        if holdRate { ratePending=completion } else { completion(!failRate) }
    }
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void) {
        var decoder=FerriteStreamDecoder();let frame=decoder.append(bytes)[0];frames.append(frame);completion(true)
        let v:[UInt8]=[6]+Array("v0.9.8".utf8)
        let response:[UInt8]
        switch frame.type {
        case 1: audio=false;response=[0,1,240,1]+v+[1,supportsAudio ? 2 : 0,1,1,0,0,0,0]
        case 2: response=[0]+v+[0,0,0,0,0,0,0,0,0,1]+Array(1...12)+[1,1]
        case 52: response=[0]+state
        case 32:
            precondition(frame.payload == [0,132,3,0] || frame.payload == [0,194,1,0], "Only scoped cable rate changes")
            response=[0]
        case 86:
            precondition(frame.payload == [0] || frame.payload == [1], "No raw/bench audio")
            audio=frame.payload == [1];response=[0,224,46,192,0]
        case 22:
            let n=Int(frame.payload[0]),at=16+n*29
            if frame.payload.count==2 && frame.payload[1]==64 { state[1]=UInt8(n) }
            else if frame.payload.count>1 {
                precondition(frame.payload.count==7 && frame.payload[1]==0x23, "Only reviewed FREQ|MODE|VFO")
                state[at] &= ~1;state[at+1]=255;state[at+2]=255
                state.replaceSubrange((at+5)...(at+8),with:frame.payload[2...5]);state[at+9]=frame.payload[6]
            }
            response=[0,UInt8(n),state[1]==n ? 1 : 0] + Array(state[(at+1)...(at+2)]) + Array(state[(at+5)...(at+10)]) +
                [0,0,0,0,0,0,0,0,(state[at]&16 != 0 ? 2:0)|(state[at]&2 != 0 ? 4:0)]
        case 51:
            precondition(frame.payload == [0])
            let letter=["A","B","C"][Int(state[1])]
            var text="screen \(screen) \"\(screen)\"\nstate locked=0 active=\(letter) keyed=- remote=0 mode=off fm=0 leave=0\nbar lock=0 vox=0\n"
            if screen == "Quick" {
                text += "row 1 \"Squelch\" \"\(squelchLevel)\" sel\n"
                for n in 2...9 { text += "row \(n) \"Setting \(n)\" \"unchanged\"\n" }
                text += "row 0 \"More\" \">\"\n"
            }
            // Deliberately exercise the standard continuation path.
            uiRemainder=Array(text.utf8)
            let first=Array(uiRemainder.prefix(100));uiRemainder.removeFirst(first.count)
            response=[0,uiRemainder.isEmpty ? 0:1]+first
            if interleaveAudio && audio { block(nextInterleaved);nextInterleaved &+= 1 }
        case 50:
            let part=Array(uiRemainder.prefix(100));uiRemainder.removeFirst(part.count)
            response=[0,uiRemainder.isEmpty ? 0:1]+part
        case 48:
            precondition(FerriteSquelchKey.allows(frame.payload))
            if frame.payload == [6,2] { screen="Quick" }
            else if frame.payload == [9,2] { screen="Home" }
            else { squelchLevel += Int(Int8(bitPattern:frame.payload[1])) }
            response=[0]
        default: preconditionFailure("Unexpected command \(frame.type); no RF, KEY, terminal, menu or record writes")
        }
        send(.init(type:frame.type|128,sequence:frame.sequence,payload:response))
    }
    private var uiRemainder:[UInt8]=[]
    func send(_ frame: FerriteFrame) { onEvent?(.bytes(try! FerriteWire.encode(frame))) }
    static let tone = (0..<192).map { n in AudioRadio.encode(Int16(12_000 * sin(2 * .pi * Double(n)/12))) }
    func block(_ sequence: UInt16, slot: UInt8 = 1, quiet: Bool = false) {
        var payload:[UInt8]=[UInt8(truncatingIfNeeded:sequence),UInt8(sequence>>8),quiet ? 255:slot,quiet ? 0:1]
        if !quiet { payload += Self.tone }
        send(.init(type:0x57,sequence:0,payload:payload))
    }
    static func encode(_ sample: Int16) -> UInt8 {
        var s=Int(sample),sign=0
        if s<0 { s = -s;sign=0x80 }
        s=min(s,32635)+132
        var exponent=7,mask=0x4000
        while exponent>0 && s&mask==0 { exponent -= 1;mask >>= 1 }
        return ~UInt8(sign | exponent<<4 | (s>>(exponent+3))&15)
    }
}

@MainActor private final class Rig {
    let prefs: UserDefaults
    let suite="RadtelAudioQA.\(UUID())"
    let hub:FerriteRadioHub
    let usb=AudioRadio(),bt=AudioRadio()
    let endpoint=RadioEndpoint(id:"usb:audio-qa",kind:.usbSerial,label:"Simulated cable")
    let ble=RadioEndpoint(id:"ble:audio-qa",kind:.bluetoothLE,label:"Simulated BLE")
    var session:FerriteRadioSession { hub.sessions[endpoint.id]! }
    var id:UUID { hub.radio(for:endpoint.id)!.id }
    init() {
        prefs=UserDefaults(suiteName:suite)!;hub=FerriteRadioHub(defaults:prefs)
        hub.makeUSB={ [usb] _ in usb };hub.makeBluetooth={ [bt] _ in bt }
        hub.updateCandidates([endpoint],kind:.usbSerial);hub.updateCandidates([ble],kind:.bluetoothLE)
        hub.connect(endpoint);hub.connect(ble)
    }
    func close(){hub.stopAll();prefs.removePersistentDomain(forName:suite)}
}

private final class NoRadio: ScanRadio,@unchecked Sendable {
    func discover(){};func start(device:UInt32,frequency:UInt32){};func stop(){};func tune(_ f:UInt32){};func tune(_ f:UInt32,mode:ReceiverMode?){}
    func scanTune(_ f:UInt32,mode:ReceiverMode)->Int{0}
    func settings()->(frequency:UInt32,mode:ReceiverMode,program:UInt32,running:Bool){(94_900_000,.broadcastFM,0,false)}
    func setMode(_ mode:ReceiverMode){};func selectHDProgram(_ p:UInt32){};func setScanMuted(_ m:Bool){};func setForceMono(_ m:Bool){};func setAudio(volume:Float,muted:Bool){}
    func setAudioTap(epoch:Int,receive:@escaping @Sendable([Float],Date)->Void){};func clearAudioTap(){}
    func snapshot()->RadioSnapshot{.init(status:"Simulated SDR",running:false)}
}
@MainActor private func wait(_ label:String,_ ready:()->Bool) async throws {
    for _ in 0..<600 {if ready(){return};try await Task.sleep(for:.milliseconds(5))}
    preconditionFailure("Timed out: \(label)")
}

@MainActor private func audioDesk(_ rig: Rig, model: RadtelCableAudio, root: URL,
                                  selector: AnyView = AnyView(Text("Radtel RT-950 Pro")),
                                  useDeskPanel: Bool = false) -> ReceiverView {
    let prefs = rig.prefs
    prefs.set(true, forKey: "HasOpenedReceiverSetup")
    let inbox = APRSMessageInbox(historyURL: nil, preferences: prefs, preferenceKey: "test.kenwood")
    let desk = RadioSession(radio: NoRadio(), preferences: prefs, pinDatabaseURL: root.appendingPathComponent("pins.sqlite"),
        transmissionFolder: root.appendingPathComponent("clips"),
        kenwoodRemoteAPRS: KenwoodRemoteAPRS(inbox: inbox, preferences: prefs))
    let fleet = DiscoveryFleet(root: root.appendingPathComponent("discovery"), preferences: prefs,
        journal: SignalJournalStore(folder: root.appendingPathComponent("journal")))
    let kenwood = KenwoodDeskModel(discover: { [] }, audioDevices: { [] }, permission: { false }, monitorAudio: false)
    let aprs = RadtelAPRSManager(hub: rig.hub, preferences: prefs)
    let receiver = aprs.receiver(for: rig.id)
    let panel = useDeskPanel
        ? AnyView(RadtelDeskPanel(hub: rig.hub, radioID: rig.id, aprs: aprs))
        : AnyView(RadtelCableAudioView(model: model, session: rig.session, aprs: receiver))
    return ReceiverView(session: desk, spaceWeatherAlerts: SpaceWeatherAlerts(), kenwood: kenwood, usesKenwood: false,
        receiverSelector: selector, readOnlyRadioPanel: panel, radtelAPRS: aprs, ferrite: rig.hub, fleet: fleet)
}

@MainActor private func bandField(_ view: NSView, frequency: String) -> NSTextField? {
    if let field = view as? NSTextField, field.stringValue == frequency { return field }
    for child in view.subviews {
        if let field = bandField(child, frequency: frequency) { return field }
    }
    return nil
}

@MainActor private func capture(_ host: NSView, _ name: String) throws {
    host.layoutSubtreeIfNeeded()
    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(to: outputDirectory.appendingPathComponent(name + ".png"))
}

@MainActor private func checkLayoutSwitch(in scratch: URL) async throws {
    let rig = Rig()
    defer { rig.close() }
    let root = scratch.appendingPathComponent(rig.suite)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let model = RadtelCableAudio(radioID: rig.id, hub: rig.hub, monitor: false,
                                 recordingRoot: outputDirectory.appendingPathComponent("layout-recordings"))
    model.start()
    try await wait("simulated cable audio") { !model.starting }
    precondition(model.active && rig.session.cableAudioActive)

    // Seed the shared review before mounting so the offscreen test does not open a modal sheet.
    // A remount would call RadtelCableAudioView.onDisappear and cancel this exact review.
    let tuning = rig.session.tuning
    tuning.prepare(try FerriteTuneInput(slot: 0, mhz: "145.520", mode: .nfm))
    try await wait("pending Band A review") { !tuning.busy }
    guard let review = tuning.review else { preconditionFailure(tuning.result ?? "Missing tuning review") }
    let originalState = rig.usb.state
    let owner = rig.session.cableAudioOwner
    let key = "ReceiverDeskLayout"
    rig.prefs.set("classic", forKey: key)
    // Observe actual selector placement independently of the stored preference.
    var selectorY: CGFloat?
    let selector = Text("Radtel RT-950 Pro").onGeometryChange(for: CGFloat.self) {
        $0.frame(in: .global).midY
    } action: { selectorY = $0 }
    rig.prefs.set(StudioAppearance.dark.rawValue, forKey: StudioAppearance.preferenceKey)
    let view = audioDesk(rig, model: model, root: root, selector: AnyView(selector))
        .defaultAppStorage(rig.prefs).background(Color(nsColor: .windowBackgroundColor))
    let host = NSHostingView(rootView: view)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 800),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(250))
    host.layoutSubtreeIfNeeded()

    model.startRecording()
    var sequence: UInt16 = 0
    for layout in ["classic", "studio", "classic"] {
        rig.prefs.set(layout, forKey: key)
        // Keep feeding the same Band B stream while SwiftUI processes each preference change.
        for _ in 0..<16 {
            rig.usb.block(sequence)
            sequence += 1
            try await Task.sleep(for: .milliseconds(16))
        }
        host.layoutSubtreeIfNeeded()
        guard let selectorY else { preconditionFailure("Missing receiver selector") }
        let position = selectorY / host.bounds.height
        precondition(layout == "studio" ? position > 0.75 : position < 0.25,
                     "Unexpected \(layout) selector position \(selectorY) in \(host.bounds)")
        precondition(model.recording && model.source?.slot == 1 && model.sampleFrames == Int(sequence) * FerriteAudioBlock.samplesPerBlock,
                     "Lost Band B audio while switching to \(layout)")
        precondition(rig.usb.opens == 1 && rig.bt.opens == 1 && rig.usb.rates == [230_400] &&
                     rig.session.cableAudioOwner == owner && rig.session.cableAudioActive,
                     "Layout switch reopened the link or changed the audio owner")
        precondition(tuning.review?.id == review.id && !tuning.applying && rig.usb.tuningWrites.isEmpty &&
                     rig.bt.tuningWrites.isEmpty && rig.usb.state == originalState,
                     "Layout switch changed the pending review or tuned the radio")
    }
    model.stopRecording()
    try await wait("recording manifest") { !model.saving }
    guard let saved = model.savedFolder else { preconditionFailure("Recording was not saved") }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let manifest = try decoder.decode(RadtelAudioRecording.Manifest.self,
        from: Data(contentsOf: saved.appendingPathComponent("recording.json")))
    precondition(manifest.issue == nil && manifest.parts.count == 1 && model.missingSequences == 0 &&
                 model.rejectedSequences == 0, "Recording split or lost blocks across layouts")
    let part = manifest.parts[0]
    let wav = try AVAudioFile(forReading: saved.appendingPathComponent(part.file))
    precondition(part.source.slot == 1 && part.frames == Int(sequence) * FerriteAudioBlock.samplesPerBlock && wav.length == Int64(part.frames),
                 "Saved Band B recording did not contain every frame")
    try capture(host, "radtel-classic")
    let frequency = String(format: "%.6f", Double(rig.session.state!.slots[0].frequencyHz) / 1_000_000)
    rig.prefs.set("studio", forKey: key)
    for (dock, size, name) in [(StudioDock.right, NSSize(width: 1320, height: 900), "radtel-studio-usb"),
                               (.bottom, NSSize(width: 1320, height: 900), "radtel-studio-bottom"),
                               (.automatic, NSSize(width: 900, height: 680), "radtel-studio-compact")] {
        window.setContentSize(size)
        rig.prefs.set(dock.rawValue, forKey: StudioDock.preferenceKey)
        for _ in 0..<16 {
            rig.usb.block(sequence); sequence += 1
            try await Task.sleep(for: .milliseconds(16))
        }
        try capture(host, name)
        guard let field = bandField(host, frequency: frequency) else { preconditionFailure("Missing Band A field in \(name)") }
        let position = field.convert(field.bounds, to: host).midX / host.bounds.width
        precondition(host.bounds.size == size && (dock == .right ? position > 0.75 : position < 0.75),
                     "Incorrect \(name) inspector at \(position) in \(host.bounds)")
        precondition(tuning.review?.id == review.id && rig.session.cableAudioOwner == owner && model.source?.slot == 1
                     && rig.usb.tuningWrites.isEmpty && rig.bt.tuningWrites.isEmpty, "Docking affected tuning or audio")
    }
    window.contentView = nil
    try await wait("review cancelled on actual dismissal") { tuning.review == nil }
    await model.stopAndWait()
    print("PASS Classic → Studio → Classic, one USB connection, unchanged tuning review, no retunes, \(wav.length) frames in one Band B WAV")
    // With USB deliberately closed, the production panel must present the already
    // connected Bluetooth Link without starting a second transport or cable audio.
    rig.hub.stop(rig.endpoint.id)
    try await wait("USB closure") { rig.hub.sessions[rig.endpoint.id]?.active != true }
    let bluetoothTuning = rig.hub.sessions[rig.ble.id]!.tuning
    bluetoothTuning.prepare(try FerriteTuneInput(slot: 0, mhz: "145.530", mode: .fm))
    try await wait("Bluetooth Band A review") { !bluetoothTuning.busy }
    guard let bluetoothReview = bluetoothTuning.review else { preconditionFailure("No pending Bluetooth review") }
    rig.prefs.set(StudioAppearance.light.rawValue, forKey: StudioAppearance.preferenceKey)
    let bluetooth = audioDesk(rig, model: model, root: root, useDeskPanel: true)
        .defaultAppStorage(rig.prefs).background(Color(nsColor: .windowBackgroundColor))
    let bluetoothHost = NSHostingView(rootView: bluetooth)
    window.appearance = NSAppearance(named: .aqua)
    window.setContentSize(NSSize(width: 1320, height: 900))
    window.contentView = bluetoothHost
    try await Task.sleep(for: .milliseconds(450))
    try capture(bluetoothHost, "radtel-studio-bluetooth")
    // This path also moves the APRS card between the desk and the inspector.
    for layout in ["classic", "studio"] {
        rig.prefs.set(layout, forKey: key)
        try await Task.sleep(for: .milliseconds(180))
        bluetoothHost.layoutSubtreeIfNeeded()
        precondition(bluetoothTuning.review?.id == bluetoothReview.id, "Rebuilding the desk discarded the Bluetooth review")
    }
    precondition(bandField(bluetoothHost, frequency: frequency) != nil &&
                 rig.hub.sessions[rig.ble.id]?.phase == .live && rig.usb.opens == 1 && rig.bt.opens == 1 &&
                 rig.bt.frames.allSatisfy { $0.type != 86 } && rig.bt.tuningWrites.isEmpty,
                 "Bluetooth desk did not follow its live Link or sent an unexpected command")
    window.contentView = nil
    try await wait("Bluetooth review dismissed") { bluetoothTuning.review == nil }
    print("PASS Studio right, bottom and narrow inspectors, Bluetooth-only Link and unchanged radio ownership")
}

@MainActor private func render<V:View>(_ view:V,_ name:String,_ size:NSSize,_ prefs:UserDefaults) async throws {
    let host=NSHostingView(rootView:view.defaultAppStorage(prefs).preferredColorScheme(.dark));host.frame = .init(origin:.zero,size:size)
    let window=NSWindow(contentRect:host.frame,styleMask:[.titled],backing:.buffered,defer:false);window.isReleasedWhenClosed=false
    window.contentView=host;window.alphaValue=0;window.orderFront(nil)
    try await Task.sleep(for:.milliseconds(250));window.setContentSize(size);host.layoutSubtreeIfNeeded()
    precondition(host.bounds.size==size,"Desk bounds changed")
    let bitmap=host.bitmapImageRepForCachingDisplay(in:host.bounds)!;host.cacheDisplay(in:host.bounds,to:bitmap)
    try bitmap.representation(using:.png,properties:[:])!.write(to:outputDirectory.appendingPathComponent("\(name).png"));window.close()
}

@_cdecl("radtel_audio_check_main")func radtelAudioCheckMain()->Int32 {
    MainActor.assumeIsolated {
        let layoutOnly = CommandLine.arguments.contains("--layout")
        // Foundation can return the system temporary directory even when run.sh sets TMPDIR.
        guard let path = ProcessInfo.processInfo.environment["TMPDIR"], path.hasPrefix("/") else {
            preconditionFailure("Use the isolated test runner")
        }
        let scratch = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        for url in [URL.applicationSupportDirectory, scratch] {
            precondition(url.resolvingSymlinksInPath().path.hasPrefix(outputDirectory.path + "/"), "Use the isolated test runner")
        }
        _=NSApplication.shared;NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.setActivationPolicy(.prohibited);NSApp.finishLaunching()
        var done=false
        Task { @MainActor in
            do {
                if layoutOnly {
                    try await checkLayoutSwitch(in: scratch)
                    done = true
                    return
                }
                var count=0
                func check(_ b:@autoclosure()->Bool,_ label:String){count += 1;precondition(b(),label)}
                check(FerriteAudioBlock.decode(255)==0 && FerriteAudioBlock.decode(128)==32124 && FerriteAudioBlock.decode(0) == -32124,"G.711 independent known samples")
                for b in 0...255 {check(abs(Int(FerriteAudioBlock.decode(UInt8(b))))<=32124,"Bounded mu-law decode")}
                let invalid:[[UInt8]] = [[],[0,0,1],[0,0,3,1],[0,0,255,8],[0,0,1,6], [0,0,1,0]+Array(repeating:255,count:192)]
                for p in invalid {
                    do {_=try FerriteAudioBlock(p);preconditionFailure("Malformed audio accepted")}catch{count += 1}
                }
                let folder=outputDirectory.appendingPathComponent("recordings-\(UUID())",isDirectory:true)
                let rig=Rig();defer{rig.close()}
                let model=RadtelCableAudio(radioID:rig.id,hub:rig.hub,monitor:false,recordingRoot:folder)
                check(model.blocker==nil && !model.active && rig.usb.opens==1,"Audio construction opened or changed Link")
                let before=rig.usb.frames.count
                rig.usb.block(0)
                check(model.sampleFrames==0 && rig.usb.frames.count==before,"Unrequested audio accepted")
                model.start();try await wait("audio start"){!model.starting}
                check(model.active && rig.session.cableAudioActive && rig.session.cableBaud==230_400,"Cable audio did not start at proved rate")
                check(rig.usb.rates==[230_400] && rig.usb.opens==1 && rig.hub.registry.leases.count==2,"Rate change reopened USB or stole other endpoint")
                check(rig.usb.frames.contains{$0.type==32 && $0.payload==[0,132,3,0]} && rig.usb.frames.contains{$0.type==86 && $0.payload==[1]},"Exact standard rate/audio commands")
                check(rig.hub.aprsWriteBlocker(radioID:rig.id)?.contains("audio")==true,"Settings handoff allowed while audio active")
                let hubRevision=rig.hub.revision
                var sessionPublications=0
                let publication=rig.session.objectWillChange.sink { sessionPublications += 1 }
                for i in 0..<16 {rig.usb.block(UInt16(i))}
                check(rig.hub.revision==hubRevision && sessionPublications==0,"Audio data rebuilt shared connection/navigation observers")
                publication.cancel()
                check(model.source?.slot==1 && model.sampleFrames==16*192 && !model.spectrum.isEmpty && !model.rows.isEmpty,"Tagged source, samples or FFT missing")
                let peak=model.spectrum.enumerated().max{$0.element<$1.element}!.offset
                check(abs(Double(peak)*12_000/2048-1000)<15,"Audio FFT mislabeled sample rate")
                let review=try await rig.session.prepareTuning(.init(slot:0,mhz:"145.520",mode:.nfm))
                check(rig.usb.tuningWrites.isEmpty,"Tuning review sent a write")
                try await rig.session.applyTuning(review)
                check(rig.usb.tuningWrites.count==1 && rig.session.state?.slots[0].frequencyHz==145_520_000 && model.source?.slot==1,"Reviewed A tuning changed B audio or failed readback")
                model.playbackEqualizer.setGain(-12, at: 2) // Cut the 1 kHz test tone only in Mac playback.
                model.muted=true;model.volume=0;model.startRecording()
                check(model.recording,"Explicit recording failed")
                for i in 16..<24 {rig.usb.block(UInt16(i))}
                rig.usb.block(24,slot:0)
                check(model.source?.slot==0 && model.rows.isEmpty,"Source change mixed spectrum history")
                rig.usb.block(25,quiet:true)
                check(model.source==nil && model.spectrum.isEmpty,"Quiet keep-alive retained a current source")
                rig.usb.block(27,slot:2)
                check(model.missingSequences==1 && model.source?.slot==2,"Sequence gap not surfaced")
                let samples=model.sampleFrames;rig.usb.block(27,slot:2);rig.usb.block(26,slot:2)
                check(model.sampleFrames==samples && model.rejectedSequences==2,"Duplicate/out-of-order audio appended")
                model.stopRecording();try await wait("recording saved"){!model.saving}
                let saved=model.savedFolder!
                let manifest=try JSONSerialization.jsonObject(with:Data(contentsOf:saved.appendingPathComponent("recording.json"))) as! [String:Any]
                let parts=manifest["parts"] as! [[String:Any]]
                check(parts.count==3,"Sources/gaps/quiet were concatenated into one WAV")
                let first=try AVAudioFile(forReading:saved.appendingPathComponent(parts[0]["file"] as! String))
                check(first.processingFormat.sampleRate==12_000 && first.processingFormat.channelCount==1 && first.length==8*192,"WAV sample rate/channel/frame accounting")
                check(manifest["sampleRate"] as? Int == Int(first.processingFormat.sampleRate) &&
                      manifest["channels"] as? Int == Int(first.processingFormat.channelCount),
                      "Manifest format disagrees with the recorded WAV")
                // A reader must use the metadata on disk, even when it differs from today's writer.
                let fixture = Data(#"{"sampleRate":8000,"channels":2,"encoding":"PCM","timing":"sample clock","parts":[]}"#.utf8)
                let decoded = try JSONDecoder().decode(RadtelAudioRecording.Manifest.self, from: fixture)
                check(decoded.sampleRate == 8000 && decoded.channels == 2 && decoded.encoding == "PCM" &&
                      decoded.timing == "sample clock", "Manifest decoder replaced saved metadata with defaults")
                let buffer=AVAudioPCMBuffer(pcmFormat:first.processingFormat,frameCapacity:AVAudioFrameCount(first.length))!;try first.read(into:buffer)
                let expected = AudioRadio.tone.map { Float(FerriteAudioBlock.decode($0)) / 32768 }
                check(Int(buffer.frameLength) == 8 * expected.count && (0..<Int(buffer.frameLength)).allSatisfy {
                    abs(buffer.floatChannelData![0][$0] - expected[$0 % expected.count]) < 0.0001
                }, "Mac mute, volume or EQ changed the recorded samples")
                model.tick()
                let diag=rig.hub.diagnosticSnapshot(rig.endpoint)
                let report=RadioDiagnosticReport(snapshot:diag,symptom:.audio)
                check(diag.activity == .audio && report.checks.contains{$0.id=="audio" && $0.state == .passed} && report.checks.contains{$0.id=="audio-continuity"},"Audio diagnostics confused capability with samples or hid gaps")
                check(!report.text().contains("145.520") && !report.text().contains(saved.path),"Support report leaked frequency/recording path")
                // The packet connection on the other port keeps its parent and
                // reviewed-transmit control reservation while USB observes audio.
                rig.hub.stop(rig.ble.id)
                let packet=try rig.hub.registry.acquire(endpointID:rig.ble.id,driver:.ferrite,access:.observation)
                let control=try rig.hub.registry.acquireFerriteControl(parentID:packet,expectedRadioID:rig.id)
                rig.usb.block(28,slot:1)
                check(model.source?.slot==1 && rig.hub.registry.leases.contains{$0.id==control},"Audio displaced independent KISS control")
                rig.hub.registry.release(control);rig.hub.registry.release(packet)
                await model.stopAndWait()
                check(!model.active && rig.session.phase == .live && !rig.session.cableAudioActive && rig.session.cableBaud==115_200,"Stop did not preserve Link and restore rate")
                check(rig.usb.rates==[230_400,115_200] && rig.usb.frames.contains{$0.type==86 && $0.payload==[0]},"Stop commands or rate restoration missing")
                check(rig.hub.aprsWriteBlocker(radioID:rig.id)==nil && rig.hub.audioActivities.isEmpty,"Stopped audio retained setup block/diagnostic ownership")
                model.start();try await wait("restart"){!model.starting}
                rig.usb.block(65535);rig.usb.block(0)
                check(model.blocks==2 && model.missingSequences==0,"Sequence wrap or restart kept old continuity")
                rig.usb.interleaveAudio=true
                let originalActive=rig.session.state!.activeSlot
                let squelch=try await rig.session.readSquelch(slot:1)
                try await rig.session.applySquelch(.init(reading:squelch,level:2))
                check(rig.usb.squelchLevel==2 && rig.session.state?.activeSlot==originalActive,"Squelch did not restore original active band")
                check(model.blocks>2 && model.source?.slot==1 && model.missingSequences==0 && rig.session.cableAudioActive && rig.session.cableBaud==230_400,"UI squelch interrupted or misrouted cable audio")
                rig.usb.interleaveAudio=false
                rig.usb.holdClose=true;rig.session.stop()
                try await wait("audio loss"){!model.active}
                check(model.problem && model.source==nil && rig.hub.registry.leases.count==1,"Link loss kept audio or released descriptor ownership early")
                rig.usb.closePending?();rig.usb.closePending=nil
                check(rig.hub.registry.leases.isEmpty,"Physical close did not release ownership")

                let failed=Rig();defer{failed.close()};failed.usb.failRate=true
                let noRate=RadtelCableAudio(radioID:failed.id,hub:failed.hub,monitor:false)
                noRate.start();try await wait("failed rate"){!noRate.active}
                check(noRate.problem && !failed.usb.frames.contains{$0.type==86},"Failed host rate still enabled audio")
                let bleOwner=UUID()
                do {try await failed.hub.sessions[failed.ble.id]!.startCableAudio(owner:bleOwner){_ in};preconditionFailure("Bluetooth audio enabled")}catch{count += 1}
                check(!failed.bt.frames.contains{$0.type==32 || $0.type==86},"BLE sent cable-only commands")

                let interrupted=Rig();defer{interrupted.close()};interrupted.usb.holdRate=true
                let earlyStop=RadtelCableAudio(radioID:interrupted.id,hub:interrupted.hub,monitor:false)
                earlyStop.start();try await wait("held rate"){interrupted.usb.ratePending != nil}
                earlyStop.stop();interrupted.usb.holdRate=false
                interrupted.usb.ratePending?(true);interrupted.usb.ratePending=nil
                try await wait("stop during negotiation"){!earlyStop.active}
                check(interrupted.session.phase == .live && interrupted.session.cableBaud==115_200 && !interrupted.session.cableAudioActive && interrupted.hub.audioActivities.isEmpty,"Stop during negotiation leaked audio, baud or ownership")

                let short=try RadtelAudioRecording(folder:folder.appendingPathComponent("bounded"),maximumFrames:192)
                let source=RadtelAudioSource(slot:1,label:"Band B",frequencyHz:nil,mode:nil,stateReadAt:nil)
                short.append(Array(repeating:0.2,count:192),source:source,at:.now)
                short.append(Array(repeating:0.2,count:192),source:source,at:.now)
                let (_,warning)=try await short.finish()
                check(warning != nil,"Bounded recording silently exceeded its sample limit")
                // Native serial descriptor rate changes, without opening a
                // physical USB device or a second descriptor for the same port.
                var master:Int32 = -1,slave:Int32 = -1;var name=[CChar](repeating:0,count:256)
                check(openpty(&master,&slave,&name,nil,nil)==0,"PTY setup")
                Darwin.close(slave);defer{Darwin.close(master)}
                let path=String(decoding:name.prefix{$0 != 0}.map{UInt8(bitPattern:$0)},as:UTF8.self)
                let port=SerialPacketPort(id:"rate-pty",name:"Simulated cable",path:path,isKenwood:false,usbVendorID:0x1A86)
                let native=try SerialPacketConnection(port:port,baud:115_200,allowWrites:true)
                try native.changeBaud(230_400);var tty=termios();check(tcgetattr(master,&tty)==0 && cfgetospeed(&tty)==230_400,"Native descriptor did not change baud")
                try native.changeBaud(115_200);native.close()

                let layout=Rig();defer{layout.close()}
                let panelModel=RadtelCableAudio(radioID:layout.id,hub:layout.hub,monitor:false,recordingRoot:folder.appendingPathComponent("layout"))
                let desk=audioDesk(layout,model:panelModel,root:folder)
                for (name,size) in [("desk-audio-compact",NSSize(width:900,height:680)),("desk-audio-wide",NSSize(width:1320,height:900))] {
                    try await render(desk,name,size,layout.prefs)
                }
                check(layout.usb.opens==1 && layout.usb.frames.filter{$0.type==86}.isEmpty,"Rendering opened audio or sent a tune")
                try await render(FerriteSquelchView(session:layout.session,slot:1),"squelch-dialog",NSSize(width:460,height:610),layout.prefs)
                print("PASS: \(count) cable-audio checks; exact USB negotiation/restore, mu-law/FFT, source/sequence boundaries, mono WAV/manifest and mute isolation, reviewed tuning, packet coexistence, failure/close ownership, native PTY rate and preserved Desk bounds. No physical radio or RF.")
                done=true
            }catch{preconditionFailure("Radtel cable audio check failed: \(error)")}
        }
        while !done {RunLoop.main.run(until:Date().addingTimeInterval(0.01))}
        return 0
    }
}
