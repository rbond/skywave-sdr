import SwiftUI
import Combine
import AppKit

@MainActor
final class SkywaveAppDelegate: NSObject, NSApplicationDelegate {
    let spaceWeatherAlerts = SpaceWeatherAlerts()
    weak var channelActivity: ChannelActivityLog?
    weak var activityMonitors: ActivityMonitorManager?
    weak var live: SkywaveLiveController?
    weak var transmissionInbox: TransmissionInbox?
    private var wakeObserver: NSObjectProtocol?
    private var terminationTask: Task<Void, Never>?
    private var sleepObserver: NSObjectProtocol?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard terminationTask == nil else { return .terminateLater }
        live?.stopAll()
        let closingRadios = !KenwoodUseMonitor.shared.uses.isEmpty || FerriteRadioHub.shared.sessions.values.contains(where: \.active) || !RadtelAPRSManager.shared.activeReceivers.isEmpty || !RadtelAudioManager.shared.activeReceivers.isEmpty
        let monitoring = activityMonitors?.plans.contains(where: \.enabled) == true || activityMonitors?.running.isEmpty == false
        guard closingRadios || monitoring || transmissionInbox?.hasPendingSaves == true
              || channelActivity?.needsFlush == true else { return .terminateNow }
        terminationTask = Task {
            await activityMonitors?.stop()
            await transmissionInbox?.drain()
            if !closingRadios {
                await channelActivity?.drain()
                terminationTask = nil
                sender.reply(toApplicationShouldTerminate: true)
                return
            }
            RadtelAPRSManager.shared.stopAll()
            let audioClosed = await RadtelAudioManager.shared.closeForTermination()
            let restored = await KenwoodUseMonitor.shared.prepareForTermination()
            let ferriteClosed = await FerriteRadioHub.shared.closeForTermination()
            let packetsClosed = await RadtelAPRSManager.shared.closeForTermination()
            await channelActivity?.drain()
            terminationTask = nil
            sender.reply(toApplicationShouldTerminate: restored && ferriteClosed && packetsClosed && audioClosed)
            if !restored || !ferriteClosed || !packetsClosed || !audioClosed {
                KenwoodUseMonitor.shared.cancelTermination()
                activityMonitors?.start()
                SkywaveLog.event(.receiver, "Quit cancelled while radio shutdown or restoration is still pending.", level: .error)
                let alert = NSAlert()
                alert.messageText = "Radio shutdown is still in progress"
                alert.informativeText = "Skywave stayed open because a radio connection did not finish closing or restoring. Check its connection and status before quitting again."
                alert.runModal()
            }
        }
        return .terminateLater
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.live?.stopAll()
                RadtelAPRSManager.shared.stopAll()
                await self?.activityMonitors?.stop()
                self?.channelActivity?.flushAfterScan()
                await self?.transmissionInbox?.drain()
                _ = await RadtelAudioManager.shared.closeForTermination()
                FerriteRadioHub.shared.stopAll()
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.activityMonitors?.start() }
        }
        activityMonitors?.start()
        spaceWeatherAlerts.start()
        SatellitePassAlerts.shared.start(store: .shared)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        SkywaveLog.event(.app, "Skywave launched (version \(version), build \(build)).")
        // Xcode launches can retain the icon from an earlier development build.
        if let url=Bundle.main.url(forResource:"AppIcon",withExtension:"icns"),
           let icon=NSImage(contentsOf:url) {
            NSApplication.shared.applicationIconImage=icon
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        DiscoveryFleet.shared.stopAll("Skywave closed")
        DiscoveryFleet.shared.reports.waitForWrites()
        DiscoveryFleet.shared.notebook.waitForWrites()
        activityMonitors?.history.waitForWrites()
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        FerriteRadioHub.shared.stopAll()
        RadtelAudioManager.shared.stopAll()
        RadtelAPRSManager.shared.stopAll()
        SkywaveLog.event(.app, "Skywave quitting.")
        SkywaveLog.shared.flush()
    }
}

@main
struct SkywaveApp: App {
    @NSApplicationDelegateAdaptor(SkywaveAppDelegate.self) private var appDelegate
    // Windows observe the session themselves. Observing it at App level also
    // rebuilds the entire scene/window graph for each receiver status update.
    @State private var session: RadioSession
    @State private var live: SkywaveLiveController
    @StateObject private var iPhoneRemote: IPhoneRemoteServer
    @StateObject private var fccRefresh = FCCIndexRefreshController()
    @StateObject private var repeaterDirectory = AmateurRepeaterDirectory()
    @State private var noaaChannel = WeatherChannel.all[0]
    @Environment(\.openWindow) private var openWindow
    init() {
        RadtelAPRSManager.shared.usbProvider = RadtelUSBPacketConnection.provider()
        let session = RadioSession()
        _session = State(initialValue: session)
        let live = SkywaveLiveController(session: session)
        _live = State(initialValue: live)
        _iPhoneRemote = StateObject(wrappedValue: IPhoneRemoteServer(session: session))
        appDelegate.live = live
        appDelegate.channelActivity = session.channelActivity
        appDelegate.activityMonitors = session.activityMonitors
        appDelegate.transmissionInbox = session.transmissionInbox
        session.startDeskActivityLogging()
    }
    var body: some Scene {
        Window("Skywave SDR", id:"receiver") {
            ReceiverDeskHostView(session: session, spaceWeatherAlerts: appDelegate.spaceWeatherAlerts)
                .safeAreaInset(edge: .top, spacing: 0) { LiveSharingBar(live: live) }
        }
            .defaultSize(width: 1100, height: 800)
            .windowResizability(.contentMinSize)
            .commands {
                CommandGroup(replacing: .appInfo) {
                    Button("About Skywave SDR", action: showAboutPanel)
                }
                ReceiverDeskCommands()
                CommandGroup(after: .windowArrangement) {
                    Button("Identify Song…") {
                        openWindow(id: "song-identification")
                        SongIdentificationStore.shared.identify()
                    }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                }
                CommandGroup(replacing: .help) {
                    Button("Skywave Help") {
                        SkywaveHelpGuide.home()
                        openWindow(id: SkywaveHelpGuide.windowID)
                    }.keyboardShortcut("?", modifiers: .command)
                    Divider()
                    Button("Diagnostics & Support…") {
                        MacDiagnosticsContext.shared.selectTarget(nil)
                        openWindow(id: "radio-diagnostics")
                    }
                    Button("Open Logs Folder", action: openLogsFolder)
                }
            }
        Window("Skywave Help", id: SkywaveHelpGuide.windowID) { SkywaveHelpGuide() }
            .defaultSize(width: 886, height: 654)
            .windowResizability(.contentMinSize)
        Settings {
            TabView {
                SkywaveSettingsView().tabItem { Label("General", systemImage: "gearshape") }
                SkywaveLiveSettings(live: live)
                    .tabItem { Label("Skywave Live", systemImage: "antenna.radiowaves.left.and.right") }
            }
        }
        .defaultSize(width: 590, height: 620)
        Window("Signal Discovery", id: "signal-discovery") { DiscoveryWorkspace(session: session, fleet: session.discoveryFleet) }
            .defaultSize(width: 960, height: 650)
            .windowResizability(.contentMinSize)
        Window("Signal ID", id: "signal-id") { SignalIDView(session: session) }
            .defaultSize(width: 1110, height: 755)
            .windowResizability(.contentMinSize)
        Window("SSTV Decode", id: "sstv-decode") { MacSSTVView(session: session) }
            .defaultSize(width: 920, height: 730)
            .windowResizability(.contentMinSize)
        Window("Song Identification", id: "song-identification") { SongIdentificationView() }
            .defaultSize(width: 390, height: 640)
            .windowResizability(.contentMinSize)
        Window("Receiver Setup", id: "receiver-setup") { ReceiverSetupView(session: session) }
            .defaultSize(width: 760, height: 660)
        Window("Diagnostics & Support", id: "radio-diagnostics") { MacRadioDiagnosticsView(session: session) }
            .defaultSize(width: 760, height: 720)
        Window("iPhone Remote", id: "iphone-remote") { IPhoneRemoteView(remote: iPhoneRemote) }
            .defaultSize(width: 560, height: 580)
        Window("Local Listening Guide", id: "listening-guide") { LocalListeningGuideView(session: session, refresh: fccRefresh) }
            .defaultSize(width: 1050, height: 740)
        Window("Transmission Inbox", id: "transmission-inbox") { TransmissionInboxView(inbox: session.transmissionInbox, monitors: session.activityMonitors) }
            .defaultSize(width: 870, height: 590)
        Window("Live Aircraft Map", id: "aircraft-map") { AircraftMapView(session: session) }
            .defaultSize(width: 1050, height: 760)
        Window("ACARS Inbox", id: "acars-inbox") { VDLInboxView(session: session, mode: .acars) }
            .defaultSize(width: 960, height: 680)
        Window("Live Ship Map", id: "ais-map") { AISMapView(session: session) }
            .defaultSize(width: 1050, height: 760)
        Window("Marine Warning Inbox", id: "navtex-inbox") { NAVTEXInboxView(session: session) }
            .defaultSize(width: 960, height: 700)
        Window("NOAA Weather Radio", id: "noaa-wx") {
            WeatherRadioView(session: session, channel: $noaaChannel)
        }
            .defaultSize(width: 790, height: 590)
        Window("Aviation WX", id: "aviation-wx") { AviationWeatherView(session: session) }
            .defaultSize(width: 1100, height: 780)
            .windowResizability(.contentMinSize)
        Window("HF Aviation", id: "hf-aviation") { HFAviationView(session: session) }
            .defaultSize(width: 1180, height: 950)
            .windowResizability(.contentMinSize)
        Window("D-STAR Listening", id: "dstar-listening") { DStarListeningView(session: session) }
            .defaultSize(width: 760, height: 820)
            .windowResizability(.contentMinSize)
        Window("D-STAR Text/Data", id: "dstar-data") { DStarDataView() }
            .defaultSize(width: 900, height: 900)
            .windowResizability(.contentMinSize)
        Window("Weather Balloon Tracker", id: "balloon-tracker") { BalloonTrackerView(session: session) }
            .defaultSize(width: 1080, height: 760)
        Window("Cockpit Weather", id: "uat-weather") { UATWeatherView(session: session) }
            .defaultSize(width: 1080, height: 760)
        Window("Local APRS Map", id: "aprs-map") { APRSMapView(session: session) }
            .defaultSize(width: 1060, height: 740)
            .windowResizability(.contentMinSize)
        Window("Kenwood APRS Map", id: "kenwood-aprs") { APRSMapView(session: session, window: .kenwood) }
            .defaultSize(width: 1060, height: 740)
            .windowResizability(.contentMinSize)
        Window("Radtel APRS Map", id: "radtel-aprs") { RadtelAPRSMapView(session: session) }
            .defaultSize(width: 1050, height: 760)
            .windowResizability(.contentMinSize)
        Window("APRS-IS Map", id: "aprs-is-map") { APRSISMapView(service: session.aprsIS) }
            .defaultSize(width: 1100, height: 900)
            .windowResizability(.contentMinSize)
        Window("Aircraft Data Inbox", id: "vdl-inbox") { VDLInboxView(session: session) }
            .defaultSize(width: 1000, height: 720)
        Window("Shortwave Weather Fax", id: "weather-fax") { WeatherFaxView(session: session) }
            .defaultSize(width: 1000, height: 760)
        Window("GNSS Lab", id: "gps-lab") { GPSSignalLabView(session: session) }
            .defaultSize(width: 1000, height: 740)
            .windowResizability(.contentMinSize)
        Window("Satellite Pass Planner", id: "satellite-planner") { SatellitePlannerView(store: .shared) }
            .defaultSize(width: 1150, height: 850)
        Window("Background Monitoring", id: "background-monitoring") { BackgroundMonitoringWorkspace(session: session) }
            .defaultSize(width: 1020, height: 720)
            .windowResizability(.contentMinSize)
        Window("Channel Activity Calendar", id: "activity-calendar") { ChannelActivityCalendarView(session: session) }
            .defaultSize(width: 1100, height: 740)
            .windowResizability(.contentMinSize)
        Window("Net Schedule", id: "net-schedule") { NetScheduleView(session: session) }
            .defaultSize(width: 1020, height: 680)
            .windowResizability(.contentMinSize)
        Window("Scan My Pins", id: "scan-pins") { PinnedScanView(session: session) }.defaultSize(width: 660, height: 540)
        Window("Antenna A/B Test", id: "antenna-test") { AntennaTestView(session: session) }.defaultSize(width: 920, height: 710)
        Window("Broadcast FM Scan",id:"fm-scan") { FMScanView(session:session) }
            .defaultSize(width:1100,height:600)
        Window("HD Weather/Traffic",id:"hd-weather") { HDWeatherView(session:session) }.defaultSize(width:1000,height:800)
        Window("GOES Satellite Weather", id: "goes-weather") { GOESWeatherView(session: session) }
            .defaultSize(width: 1080, height: 760)
        Window("Backyard Weather Sensors", id: "weather-sensors") { WeatherSensorView(session: session) }
            .defaultSize(width: 1020, height: 720)
        Window("WSPR Propagation Map", id: "wspr") { WSPRView(session: session) }
            .defaultSize(width: 1050, height: 760)
            .windowResizability(.contentMinSize)
        Window("Nearby Public Safety Radio",id:"nearby-radio") { NearbyRadioView(session: session, refresh: fccRefresh) }
            .defaultSize(width: 1200, height: 750)
        Window("Nearby Amateur Repeaters", id: "nearby-repeaters") {
            NearbyRepeatersView(session: session, directory: repeaterDirectory)
        }
        .defaultSize(width: 980, height: 660)
        Window("U.S. Frequency Allocations", id: "us-spectrum-chart") { SpectrumChartView(chart: .allocations) }
            .defaultSize(width: 1120, height: 780)
        Window("ARRL Amateur Band Chart", id: "arrl-spectrum-chart") { SpectrumChartView(chart: .amateur) }
            .defaultSize(width: 1120, height: 780)
        Window("RF Band Guide", id: "rf-band-guide") { RFBandGuideView() }
            .defaultSize(width: 880, height: 520)
        Window("Space Weather & HF Propagation", id: "space-weather") {
            SpaceWeatherView(alerts: appDelegate.spaceWeatherAlerts)
        }
        Window("Digital Modes Activity Map", id: "ft-activity") { FTActivityView(session: session) }
            .defaultSize(width: 1020, height: 780)
            .windowResizability(.contentMinSize)
        Window("Cellular Explorer", id: "cellular-explorer") { CellularExplorerView(session: session) }
            .defaultSize(width: 980, height: 820)
        Window("GMRS Radio",id:"gmrs-radio") { PersonalRadioView(session:session,service:.gmrs) }.defaultSize(width:900,height:850)
        Window("FRS Radio",id:"frs-radio") { PersonalRadioView(session:session,service:.frs) }.defaultSize(width:900,height:800)
        Window("Wi-Fi", id: "wifi") { WiFiView() }.defaultSize(width: 1060, height: 820)
        Window("Bluetooth", id: "bluetooth") { BluetoothView() }.defaultSize(width: 1060, height: 820)
        #if !SKYWAVE_WITHOUT_ATSC
        Window("Broadcast TV", id: "broadcast-tv") { BroadcastTVView(session: session) }
            .defaultSize(width: 1040, height: 650)
        #endif
        Window("Amateur Radio", id: "amateur-radio") { AmateurRadioView(session: session) }
        Window("Amateur RTTY", id: "rtty") { RTTYView(session: session) }
            .defaultSize(width: 820, height: 610)
        Window("Shortwave Guide", id: "shortwave-guide") { ShortwaveGuideView(session: session) }
            .defaultSize(width: 810, height: 740)
        Window("Digital Voice Hotspot", id: "digital-voice-hotspot") { PiStarMonitorView() }
            .defaultSize(width: 980, height: 690)
        Window("Meshtastic Explorer", id: "meshtastic-explorer") { MeshtasticExplorerView(session: session) }
            .defaultSize(width: 940, height: 680)
        Window("Railroad Radio",id:"railroad-radio") { PersonalRadioView(session:session,service:.railroad) }.defaultSize(width:1000,height:900)
        Window("Marine VHF", id: "marine-vhf") { PersonalRadioView(session: session, service: .marine) }
            .defaultSize(width: 1040, height: 870)
        Window("MURS Radio",id:"murs-radio") { PersonalRadioView(session:session,service:.murs) }.defaultSize(width:900,height:750)
        Window("CB Radio",id:"cb-radio") { CBRadioView(session:session) }
            .defaultSize(width:850,height:850)
        Window("Broadcast AM Scan",id:"am-scan") { AMScanView(session:session) }
            .defaultSize(width:760,height:570)
        Window("Emergency Frequencies", id: "emergency-frequencies") { EmergencyFrequenciesView() }
            .defaultSize(width: 940, height: 740)
        Window("NWS Location Weather", id: "nws-location-weather") { NWSLocationWeatherView() }
            .defaultSize(width: 940, height: 800)
        Window("AUXFOG Field Guide", id: "auxfog-guide") { AuxiliaryGuideView(store: .shared) }
            .defaultSize(width: 1100, height: 850)
            .windowResizability(.contentMinSize)
        Window("FCC Daily Digest", id: "fcc-news") { RadioNewsView(source: .fcc) }
            .defaultSize(width: 700, height: 660)
        Window("ARRL News", id: "arrl-news") { RadioNewsView(source: .arrl) }
            .defaultSize(width: 700, height: 660)
        Window("Behind the Signal", id: "radio-software-credits") { RadioSoftwareCreditsView() }
            .defaultSize(width: 820, height: 680)
    }

    private func showAboutPanel() {
        let credits = NSAttributedString(string: "Robert W. Bond - KM4YSC\nrbond@robertbond.com")
        NSApplication.shared.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    private func openLogsFolder() {
        do {
            try SkywaveLog.prepareFolder()
            guard NSWorkspace.shared.open(SkywaveLog.folder) else {
                throw RadioError.message("Finder couldn’t open the folder.")
            }
        } catch {
            SkywaveLog.failure(.app, "Could not open the logs folder.", error)
            let alert = NSAlert()
            alert.messageText = "Couldn’t open the logs folder"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}
struct GPSReceiverActivityBanner: View {
    let title: String
    let detail: String
    let phase: String
    let receiving: Bool
    let stopping: Bool
    var stop: () -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Label(title, systemImage: "location.circle").font(.headline)
                Text(detail).font(.caption).lineLimit(1).help(detail)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Label(phase, systemImage: "circle.fill")
                .font(.caption).foregroundStyle(receiving ? Color.green : Color.orange).fixedSize()
            Button("Open GNSS Lab") { openWindow(id: "gps-lab") }
            Button("Stop", action: stop).disabled(stopping)
        }
        .padding(9)
        .background(.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct ReceiverView: View {
    @ObservedObject private var aprsMessageRoute = APRSMessageRoute.shared
    @ObservedObject private var internetStationRoute = APRSISActivityRoute.shared
    @State private var showAPRSMessage = false
    @ObservedObject var session: RadioSession
    @ObservedObject private var externalTelemetry: ExternalReceiverTelemetry
    let spaceWeatherAlerts: SpaceWeatherAlerts
    @ObservedObject var kenwood: KenwoodDeskModel
    let usesKenwood: Bool
    let selectStudioReceiver: ((String) -> Void)?
    let receiverSelector: AnyView
    var compactReceiverSelector: AnyView = AnyView(EmptyView())
    var readOnlyRadioPanel: AnyView? = nil
    var radioStatusBar: AnyView? = nil
    @ObservedObject private var radtelAPRS: RadtelAPRSManager
    @ObservedObject private var radtelAudio = RadtelAudioManager.shared
    @ObservedObject private var ferrite: FerriteRadioHub
    var inspectedReceiverID: UInt32? = nil

    init(session: RadioSession, spaceWeatherAlerts: SpaceWeatherAlerts, kenwood: KenwoodDeskModel,
         usesKenwood: Bool, receiverSelector: AnyView, compactReceiverSelector: AnyView = AnyView(EmptyView()),
         readOnlyRadioPanel: AnyView? = nil, radioStatusBar: AnyView? = nil,
         inspectedReceiverID: UInt32? = nil, radtelAPRS: RadtelAPRSManager? = nil,
         ferrite: FerriteRadioHub? = nil, fleet: DiscoveryFleet? = nil,
         selectStudioReceiver: ((String) -> Void)? = nil) {
        self.selectStudioReceiver = selectStudioReceiver
        self.session = session; self.spaceWeatherAlerts = spaceWeatherAlerts; self.kenwood = kenwood
        self.usesKenwood = usesKenwood; self.receiverSelector = receiverSelector
        self.compactReceiverSelector = compactReceiverSelector; self.inspectedReceiverID = inspectedReceiverID
        self.readOnlyRadioPanel = readOnlyRadioPanel
        self.radioStatusBar = radioStatusBar
        self.radtelAPRS = radtelAPRS ?? .shared
        self.ferrite = ferrite ?? .shared
        self._externalTelemetry = ObservedObject(wrappedValue: session.externalReceiverTelemetry)
        let fleet = fleet ?? session.discoveryFleet
        self.fleet = fleet
        self._hunt = ObservedObject(wrappedValue: fleet.hunt(for: session.listeningReceiver))
    }
    @Environment(\.openWindow) private var openWindow
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var radio: any ScanRadio { session.radio }
    @State private var state = RadioSnapshot()
    @State private var inspectedState: RadioSnapshot?
    @State private var inspectedStateReceiverID: UInt32?
    @State private var frequency = "100.000"
    @FocusState private var frequencyFocused: Bool
    @State private var tuningEngine: ObjectIdentifier?
    @State private var displayedTuning: ReceiverTuneReadout?
    @State private var rows: [[Float]] = []
    @State private var frozenWaterfall: FrozenWaterfall?
    private let fleet: DiscoveryFleet
    @ObservedObject private var hunt: SignalHunt
    @State private var detector = WaterfallDetector()
    @State private var waterfallPin: PinnedStation?
    @State private var waterfallZoom = 1.0
    @State private var spectrumDisplay = SpectrumDisplay.live
    @State private var liveBandExpanded = true
    @State private var spectrumTrace = ReceiverSpectrumTrace()
    @State private var wideCapture = WideCaptureDeskTrace()
    @State private var confirmingWideCapture = false
    @State private var cpuMeter = ProcessCPUMeter()
    @AppStorage("ReceiverDeskSpectrumRange") private var spectrumRange = SpectrumLevelRange.automatic
    @AppStorage("ReceiverDeskSpectrumSmoothing") private var spectrumSmoothing = SpectrumSmoothing.raw
    @AppStorage("KenwoodDeskListeningBand") private var kenwoodListeningBandRaw = 1
    @AppStorage("KenwoodDeskPort") private var kenwoodPortID = ""
    @AppStorage("KenwoodDeskAudio") private var kenwoodAudioID = ""
    @ObservedObject private var kenwoodUse = KenwoodUseMonitor.shared

    private enum SpectrumDisplay: String, CaseIterable {
        case live = "Live Spectrum & Waterfall"
        case fullFM = "Full FM Spectrum"
    }

    private struct FrozenWaterfall {
        let capturedAt = Date()
        let snapshot: RadioSnapshot
        let rows: [[Float]]
        let wideRows: [[Float]]
        let detections: WaterfallDetector
        let hints: [UUID: HuntHint]
        let range: SpectrumRange?
    }

    private struct ReceiverBarActivity {
        let band: ScanBand
        let receiver: RadioDevice?
        let snapshot: RadioSnapshot

        var receiving: Bool {
            guard snapshot.receiving else { return false }
            if case .noaaWeather(let channel) = band {
                return snapshot.mode == .weather && WeatherChannel.all.contains {
                    $0.id == channel && $0.frequency == snapshot.tunedFrequency
                }
            }
            return true
        }
    }
    @State private var forceMono = false
    @State private var hdProgram: UInt32 = 0
    @State private var mode = ReceiverMode.broadcastFM
    @State private var explorer: DeskExplorer?
    @AppStorage("PinnedStationsExpanded") private var pinsExpanded = true
    @AppStorage("ReceiverDeskSignalControlsExpanded") private var signalControlsExpanded = false
    @State private var classicAircraftControlsVisible = true
    @AppStorage("KenwoodDeskConnection") private var deskConnection = KenwoodDeskConnection.usb
    @AppStorage("HasOpenedReceiverSetup") private var hasOpenedReceiverSetup = false
    @State private var pinToEdit: PinnedStation?
    @State private var pinToRemove: PinnedStation?
    @State private var confirmingPinRemoval = false
    @State private var pinRemovalError: String?
    @State private var showingDetails = false
    @State private var inputError: String?
    @AppStorage(StudioAppearance.preferenceKey) private var studioAppearance = StudioAppearance.system
    @AppStorage(StudioDock.preferenceKey) private var studioDock = StudioDock.automatic
    @AppStorage(StudioPreference.sidebar) private var studioSidebarVisible = true
    @AppStorage(StudioPreference.width) private var studioSidebarWidth = 212.0
    @AppStorage(StudioPreference.activity) private var studioActivityVisible = true
    @AppStorage(StudioPreference.pins) private var studioPinsVisible = true
    @AppStorage(StudioPreference.controls) private var studioControlsVisible = true
    @AppStorage("ReceiverDeskPhysicalRadio") private var studioRadtelID = ""
    @State private var studioSignalID = false
    @State private var studioMaximized = false
    @State private var studioActivityID: String?
    @State private var studioAllPins = false
    @State private var timer = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    private var hz: UInt32? {
        guard let mhz = Double(frequency), mhz.isFinite, (0.001...2000).contains(mhz) else { return nil }
        let hz = UInt32((mhz * 1_000_000).rounded())
        return tuningRange.contains(hz) ? hz : nil
    }

    private var tuningRange: ClosedRange<UInt32> {
        let family = session.listeningReceiver?.family ?? .rtlSDR
        return family == .sdrplay && session.selectedAntenna == .highZ ? 1_000...30_000_000 : family.frequencyRange
    }

    private enum ActivityBanner: Identifiable {
        case sdr(ScanBand), aprs(APRSSerialActivity), kenwoodBluetooth(MacKenwoodBluetoothActivity), kenwood(KenwoodDigitalActivity), external(String), phone(PhoneReceiverActivity), desk(DeskReceiverActivity), deskKenwood, phoneKenwood(KenwoodPortUse), kenwoodData(KenwoodPortUse), kenwoodGPS(KenwoodPortUse), radtel(RadtelAPRS), radtelAudio(RadtelCableAudio), radtelGPS(String, FerriteGPSActivity)
        var id: String {
            switch self {
            case .sdr(let band): "sdr:\(band)"
            case .aprs: "usb-aprs"
            case .kenwoodBluetooth: "kenwood-bluetooth-aprs"
            case .kenwood(let activity): activity.id.uuidString
            case .external(let name): "external:\(name)"
            case .phone(let activity): "phone:\(activity.id)"
            case .desk(let activity): "desk:\(activity.id)"
            case .deskKenwood: "kenwood-desk-audio"
            case .phoneKenwood(let use): "phone-kenwood:\(use.id)"
            case .kenwoodData(let use): "kenwood-data:\(use.id)"
            case .kenwoodGPS(let use): "kenwood-gps:\(use.id)"
            case .radtel(let receiver): "radtel-aprs:\(receiver.radioID)"
            case .radtelAudio(let receiver): "radtel-audio:\(receiver.radioID)"
            case .radtelGPS(let endpointID, let activity): "radtel-gps:\(endpointID):\(activity.ownerID)"
            }
        }
    }
    private var activityBanners: [ActivityBanner] {
        var banners = session.receiverActivities.map(ActivityBanner.sdr)
        banners += radtelAPRS.activeReceivers.map(ActivityBanner.radtel)
        banners += radtelAudio.activeReceivers.map(ActivityBanner.radtelAudio)
        banners += ferrite.gpsActivities.sorted { $0.key < $1.key }.map { .radtelGPS($0.key, $0.value) }
        if let activity = session.usbAPRSActivity { banners.append(.aprs(activity)) }
        if let activity = session.kenwoodBluetoothActivity { banners.append(.kenwoodBluetooth(activity)) }
        banners += session.kenwoodDigitalActivities.map(ActivityBanner.kenwood)
        banners += session.externalReceiverReservations.map { .external($0.name) }
        banners += session.phoneReceiverActivities.map(ActivityBanner.phone)
        banners += session.deskReceiverActivities.map(ActivityBanner.desk)
        if kenwood.busy { banners.append(.deskKenwood) }
        banners += kenwoodUse.phoneAudioUses.map(ActivityBanner.phoneKenwood)
        banners += kenwoodUse.uses.filter { $0.owner == .dstarData }.map(ActivityBanner.kenwoodData)
        banners += kenwoodUse.uses.filter { $0.owner == .gnss || $0.owner == .bluetoothGNSS }.map(ActivityBanner.kenwoodGPS)
        func isSelected(_ banner: ActivityBanner) -> Bool {
            switch banner {
            case .kenwood: usesKenwood
            case .aprs(let activity): usesKenwood && activity.kenwoodPortID != nil
            case .kenwoodBluetooth: usesKenwood
            case .sdr(let band): !usesKenwood && session.assignedReceiver(for: band)?.id == viewedReceiverID
            case .external(let name): !usesKenwood && session.externalReceiver(for: name)?.id == viewedReceiverID
            case .phone(let activity): !usesKenwood && activity.device.id == viewedReceiverID
            case .desk(let activity): !usesKenwood && activity.device.id == viewedReceiverID
            case .deskKenwood: usesKenwood
            case .phoneKenwood: usesKenwood
            case .kenwoodData: usesKenwood
            case .kenwoodGPS: usesKenwood
            case .radtel, .radtelAudio, .radtelGPS: readOnlyRadioPanel != nil
            }
        }
        return banners.sorted { isSelected($0) && !isSelected($1) }
    }

    private var kenwoodDeskActivity: KenwoodDeskActivity? {
        KenwoodDeskActivity.current(portID: kenwoodPortID, digital: session.kenwoodDigitalActivities,
                                    aprs: session.usbAPRSActivity, uses: kenwoodUse.uses)
    }

    private var bluetoothDeskSelected: Bool {
        session.kenwoodBluetoothAPRS.active || (deskConnection == .bluetooth && kenwoodDeskActivity == nil && !kenwood.busy)
    }

    private var viewedReceiverID: UInt32 { inspectedReceiverID ?? session.selectedDevice }
    private var viewedReceiver: RadioDevice? { session.receiverDevices.first { $0.id == viewedReceiverID } }
    private var viewedExternal: ExternalReceiverReservation? {
        session.externalReceiverReservations.first { $0.device.id == viewedReceiverID }
    }
    private var viewedSnapshot: RadioSnapshot {
        if viewedReceiverID == session.selectedDevice && viewedExternal == nil { return state }
        if inspectedStateReceiverID == viewedReceiverID, let inspectedState { return inspectedState }
        return RadioSnapshot(status: viewedReceiver == nil ? "Receiver unavailable" : "No active session on this receiver.")
    }
    private var inspectingSDR: Bool {
        !usesKenwood && (viewedReceiverID != session.selectedDevice || viewedExternal != nil ||
            session.receiverActivities.contains { $0.supportsIndependentReception && session.assignedReceiver(for: $0)?.id == viewedReceiverID })
    }

    var body: some View {
        let activity = receiverBarActivity
        // Only the selector moves. The desk, live panels and their lifecycle handlers
        // retain identity across layout changes, including a pending handheld review.
        VStack(spacing: 0) {
            if layout == .classic {
                receiverSelectionBar(activity: activity)
                Divider()
            }
            HStack(spacing: 0) {
                if layout == .classic || studioSidebarVisible {
                    sidebar.frame(width: layout == .classic ? 192 : min(242, max(192, studioSidebarWidth)))
                    Divider()
                }
                deskContent
            }
            if layout == .studio {
                Divider()
                studioActivityStrip
            }
            Divider()
            if readOnlyRadioPanel != nil {
                if let radioStatusBar { radioStatusBar }
                else {
                Text("Radtel / Ferrite · Live state, reviewed tuning and USB cable audio · No RF I/Q")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }
            } else if usesKenwood, bluetoothDeskSelected { MacKenwoodBluetoothStatusBar(link: session.kenwoodBluetoothAPRS.link) }
            else if usesKenwood { kenwoodStatusBar }
            else { receiverStatusBar(activity: activity) }
        }
        .frame(minWidth: 900, minHeight: layout == .classic && signalControlsExpanded && (usesKenwood || (liveBandExpanded && spectrumDisplay == .live)) ? 750 : 680)
        .environment(\.receiverDeskLayout, layout)
        .preferredColorScheme(layout == .studio ? studioAppearance.scheme : .dark)
        .sheet(item: $pinToEdit) { station in
            PinnedStationEditor(session: session, station: station)
        }
        .alert("Remove this pinned station?", isPresented: $confirmingPinRemoval, presenting: pinToRemove) { station in
            Button("Remove Pin", role: .destructive) {
                do {
                    try session.removePin(station.id)
                    pinRemovalError = nil
                } catch {
                    pinRemovalError = error.localizedDescription
                }
                pinToRemove = nil
            }
            Button("Cancel", role: .cancel) { pinToRemove = nil }
        } message: { station in
            Text("\(station.name) · \(station.frequencyLabel)")
        }
        .onAppear {
            session.receiverDeskOpened()
            if internetStationRoute.event != nil { openWindow(id: "aprs-is-map") }
            if aprsMessageRoute.event != nil { showAPRSMessage = true }
            spaceWeatherAlerts.setOpenDashboard { [openWindow] in openWindow(id: "space-weather") }
            SatellitePassAlerts.shared.setOpenPlanner { [openWindow] in
                NSApplication.shared.activate()
                openWindow(id: "satellite-planner")
            }
            radio.discover()
            refreshTuningReadout()
            if !hasOpenedReceiverSetup {
                hasOpenedReceiverSetup = true
                openWindow(id: "receiver-setup")
            }
        }
        .onDisappear { session.receiverDeskClosed() }
        .onChange(of: internetStationRoute.event) { _, event in
            if event != nil {
                NSApplication.shared.activate()
                openWindow(id: "aprs-is-map")
            }
        }
        .onChange(of: aprsMessageRoute.event) { _, event in
            if event != nil {
                NSApplication.shared.activate()
                if aprsMessageRoute.origin == .aprsIS {
                    showAPRSMessage = false
                    openWindow(id: "aprs-is-map")
                } else { showAPRSMessage = true }
            }
        }
        .sheet(isPresented: $showAPRSMessage, onDismiss: { aprsMessageRoute.clear() }) {
            Group {
                if aprsMessageRoute.origin == .aprsIS {
                    APRSISMapView(service: session.aprsIS)
                } else if aprsMessageRoute.origin == .bluetooth {
                    APRSDirectToolsView(link: session.kenwoodBluetoothAPRS.link,
                        panel: aprsMessageRoute.destination == .stations ? .stations : .messages,
                        recipient: aprsMessageRoute.destination == .messages ? aprsMessageRoute.source : "",
                        initialStationID: aprsMessageRoute.destination == .stations ? aprsMessageRoute.source : nil,
                        onDiagnostics: { MacDiagnosticsContext.shared.selectTarget("kenwood-bluetooth") })
                } else if aprsMessageRoute.origin == .radtel {
                    if let id = aprsMessageRoute.radioID, let receiver = RadtelAPRSManager.shared.receiver(for: id) {
                        APRSLocalToolsView(session: session, source: .radtel,
                            panel: aprsMessageRoute.destination == .stations ? .stations : .messages,
                            initialStationID: aprsMessageRoute.destination == .stations ? aprsMessageRoute.source : nil,
                            initialRecipient: aprsMessageRoute.destination == .messages ? aprsMessageRoute.source : "", radtel: receiver)
                    } else { Text("The Radtel associated with this notification is not in Receiver Setup.").padding() }
                } else {
                    APRSLocalToolsView(session: session, source: aprsMessageRoute.origin == .sdr ? .sdr : session.kenwoodRemoteAPRS.serial.activity?.source ?? .kiss,
                        panel: aprsMessageRoute.destination == .stations ? .stations : .messages,
                        initialStationID: aprsMessageRoute.destination == .stations ? aprsMessageRoute.source : nil,
                        initialRecipient: aprsMessageRoute.destination == .messages ? aprsMessageRoute.source : "")
                }
            }.id(aprsMessageRoute.event)
        }
        .environment(\.studioMapDetail, layout == .studio)
        .onDisappear { endExploring(); fleet.stopAll("Receiver Desk closed") }
        .onChange(of: hunt.range) { _, _ in if !wideWaterfall { waterfallZoom = 1 } }
        .onChange(of: usesKenwood) { _, _ in
            detector = WaterfallDetector()
            frozenWaterfall = nil
            waterfallPin = nil
            rows.removeAll()
            wideCapture = WideCaptureDeskTrace()
            spectrumTrace = ReceiverSpectrumTrace()
        }
        .onChange(of: session.selectedDevice) { _, _ in
            detector = WaterfallDetector()
            state = radio.snapshot(); rows.removeAll(); spectrumTrace = ReceiverSpectrumTrace()
            wideCapture = WideCaptureDeskTrace()
            confirmingWideCapture = false
            waterfallPin = nil
            frozenWaterfall = nil; frequencyFocused = false; refreshTuningReadout()
        }
        .onChange(of: inspectedReceiverID) { _, _ in refreshInspectedState() }
        .onChange(of: session.activeProfileID) { _, _ in pinRemovalError = nil }
        .onChange(of: spectrumSmoothing) { _, smoothing in
            spectrumTrace = ReceiverSpectrumTrace()
            wideCapture.resetSmoothing(smoothing)
            if state.running { spectrumTrace.update(state.spectrum, smoothing: smoothing) }
        }
        .onChange(of: session.tuneRequest) { _, request in
            guard let request else { return }
            if waterfallPin?.frequency != request.frequency || waterfallPin?.mode != request.mode { waterfallPin = nil }
            if explorer?.requestID != request.id { endExploring() }
            mode = request.mode
            frequency = frequencyText(request.frequency)
            hdProgram = radio.settings().program
            inputError = nil
        }
        .onReceive(timer) { _ in
            let next = radio.snapshot()
            session.updateReceiverSelection(next.devices)
            refreshInspectedState()
            refreshTuningReadout()
            if let explorer {
                if explorer.device != session.selectedDevice || explorer.engine != ObjectIdentifier(radio as AnyObject) ||
                    usesKenwood || inspectingSDR || readOnlyRadioPanel != nil || session.listeningBusy ||
                    hunt.overnight.running || session.listeningReceiver.map(session.phoneOwns) == true {
                    endExploring()
                } else {
                    explorer.update(next)
                }
            }
            if next.tuneEpoch != state.tuneEpoch || next.tunedFrequency != state.tunedFrequency
                || next.mode != state.mode || (state.running && !next.running) {
                if !next.running || waterfallPin?.frequency != next.tunedFrequency || waterfallPin?.mode != next.mode {
                    waterfallPin = nil
                }
                rows.removeAll()
                spectrumTrace = ReceiverSpectrumTrace()
            }
            fleet.pump(session)
            detector = hunt.stream.detector
            if !usesKenwood { wideCapture.receive(next, after: state, smoothing: spectrumSmoothing) }
            if !usesKenwood, next.running, next.frame != state.frame, !next.spectrum.isEmpty {
                spectrumTrace.update(next.spectrum, smoothing: spectrumSmoothing)
                let waterfallBins = explorer != nil && !next.exploreSpectrum.isEmpty
                    ? next.exploreSpectrum : (next.activitySpectrum.isEmpty ? next.spectrum : next.activitySpectrum)
                if let old = rows.first, old.count != waterfallBins.count { rows.removeAll() }
                rows.insert(waterfallBins, at: 0)
                if rows.count > 100 { rows.removeLast() }
            }
            state = next
            cpuMeter.update()
        }
    }

    // Keep each active handheld panel at a stable position even when its surrounding
    // navigation, inspector, or radio selector changes. Teardown belongs to the window.
    private var deskContent: some View {
        VStack(alignment: .leading, spacing: layout == .studio ? 9 : 12) {
            if layout == .classic { receiverActivityPane }
            else { studioHeader }
            if let readOnlyRadioPanel {
                ScrollView { readOnlyRadioPanel.frame(maxWidth: .infinity, alignment: .leading) }
            } else {
                if layout == .classic {
                    HStack(spacing: 10) {
                        LocationProfileControls(session: session)
                        receptionProfile
                    }
                    pinnedSection
                } else if usesKenwood || inspectingSDR {
                    studioPins
                }
                if usesKenwood {
                    KenwoodDeskView(model: kenwood, session: session, sharedSignal: session.kenwoodDigitalSignal,
                                    signalControlsExpanded: $signalControlsExpanded,
                                    externalActivity: kenwoodDeskActivity, receiverSelector: compactReceiverSelector)
                } else if inspectingSDR {
                    sdrActivityPanel
                } else if layout == .studio {
                    studioSDR
                } else {
                    tuningControls
                    if !session.listeningBusy { stationDetails }
                    spectrumPanel
                }
            }
        }
        .padding(.horizontal, layout == .studio ? 14 : 18)
        .padding(.vertical, layout == .studio ? 10 : 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(layout == .studio ? StudioDeskColors.workArea : Color.clear)
    }

    // The inspected SDR can differ from the one supplying the live waterfall.
    private var profileReceiver: RadioDevice? {
        usesKenwood || readOnlyRadioPanel != nil ? nil : viewedReceiver
    }

    @ViewBuilder private var receptionProfile: some View {
        if let device = profileReceiver {
            DeskReceptionProfiles(session: session, device: device, fleet: fleet)
                .id(device.physicalIdentity)
        }
    }

    private var receiverActivityPane: some View {
        let banners = activityBanners
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Receiver activity").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if banners.isEmpty {
                    Text("No active receiver sessions.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !banners.isEmpty {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(banners) { banner in
                            activityDetail(banner)
                        }
                    }
                }
                // Grow with the active rows; scroll beyond three full rows.
                .frame(height: min(162, CGFloat(banners.count) * 56))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func activityDetail(_ banner: ActivityBanner) -> some View {
        switch banner {
        case .sdr(let band): scanBanner(band)
        case .aprs(let activity): usbAPRSBanner(activity)
        case .kenwoodBluetooth(let activity): kenwoodBluetoothBanner(activity)
        case .kenwood(let activity): kenwoodDigitalBanner(activity)
        case .external(let name): externalReceiverBanner(name)
        case .phone(let activity): phoneReceiverBanner(activity)
        case .desk(let activity): deskReceiverBanner(activity)
        case .deskKenwood: kenwoodDeskPlaybackBanner
        case .phoneKenwood(let use): phoneKenwoodBanner(use)
        case .kenwoodData(let use): kenwoodDataBanner(use)
        case .kenwoodGPS(let use): kenwoodGPSBanner(use)
        case .radtel(let receiver): RadtelAPRSActivityBanner(receiver: receiver)
        case .radtelAudio(let receiver): RadtelCableAudioActivityBanner(receiver: receiver)
        case .radtelGPS(let endpointID, let activity): radtelGPSBanner(endpointID: endpointID, activity: activity)
        }
    }

    private var kenwoodDeskPlaybackBanner: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Label("Mac Audio · Kenwood · \(kenwood.listeningBand.label)", systemImage: "speaker.wave.2").font(.headline)
                Text(kenwood.status).font(.caption).lineLimit(1).help(kenwood.status)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let state = kenwood.receiverState {
                Text("\(frequencyText(state.frequency)) MHz · \(KenwoodReceiveMode(rawValue: state.mode)?.label ?? "Radio mode")").monospacedDigit()
            }
            Label(kenwood.receptionPhase, systemImage: "circle.fill")
                .font(.caption).foregroundStyle(kenwood.receiving ? Color.green : Color.orange)
            Button("Stop Kenwood") { kenwood.stop() }
        }.padding(9).background(.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private func kenwoodGPSBanner(_ use: KenwoodPortUse) -> some View {
        GPSReceiverActivityBanner(title: "Kenwood · \(use.owner == .bluetoothGNSS ? "Bluetooth" : "USB") GPS",
            detail: use.detail ?? "GNSS Lab · \(use.phase.rawValue)", phase: use.phase.rawValue,
            receiving: use.phase == .receiving, stopping: use.phase == .stopping,
            stop: { kenwoodUse.stop(use.id) })
    }

    private func radtelGPSBanner(endpointID: String, activity: FerriteGPSActivity) -> some View {
        let radio = ferrite.radio(for: endpointID)
        let endpoint = radio?.endpoints.first { $0.id == endpointID }
        let transport = endpoint?.kind == .bluetoothLE ? "Bluetooth" : "USB"
        return GPSReceiverActivityBanner(title: "Radtel · \(transport) GPS\(radio.map { " · \($0.hardwareIdentity.suffix(6).uppercased())" } ?? "")",
            detail: activity.status, phase: activity.phase.rawValue,
            receiving: activity.phase == .fix, stopping: false,
            stop: { _ = ferrite.stopGPSActivity(endpointID: endpointID, ownerID: activity.ownerID) })
    }

    private func kenwoodDataBanner(_ use: KenwoodPortUse) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("D-STAR Text/Data · Kenwood").font(.headline)
                Text(use.detail ?? "Opening digital-data stream; radio mode is set manually.")
                    .font(.caption).lineLimit(1).help(use.detail ?? "")
            }.frame(maxWidth: .infinity, alignment: .leading)
            Label(use.phase.rawValue, systemImage: "circle.fill")
                .font(.caption).foregroundStyle(use.phase == .connected ? Color.green : .orange).fixedSize()
            Button("Stop") { kenwoodUse.stop(use.id) }.disabled(use.phase == .stopping)
            Button("Open Text/Data") { openWindow(id: "dstar-data") }
        }.padding(9).background(.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private func phoneKenwoodBanner(_ use: KenwoodPortUse) -> some View {
        let audience = session.phoneReceiverAudiences["kenwood:\(use.portID)"] ?? []
        let label = PhoneReceiverAudience.label(audience) ?? "Started from iPhone"
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Label("iPhone Radio · Kenwood\(use.listeningBand.map { " · \($0.label)" } ?? "")", systemImage: "iphone").font(.headline)
                Text(use.phase == .stopping ? "Restoring original radio settings…" : label)
                    .font(.caption).lineLimit(1).help(label)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let frequency = use.listeningFrequency {
                Text("\(frequencyText(frequency)) MHz\(use.listeningMode.flatMap(KenwoodReceiveMode.init).map { " · \($0.label)" } ?? "")").monospacedDigit()
            }
            Label(use.phase == .stopping ? "Restoring settings" : use.phase.rawValue, systemImage: "circle.fill")
                .font(.caption).foregroundStyle(use.phase == .receiving ? Color.green : Color.orange)
            Button("Stop Kenwood") { kenwoodUse.stop(use.id) }.disabled(use.phase == .stopping)
                .help("Stop iPhone-owned Kenwood audio and restore the original radio settings.")
        }.padding(9).background(.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private func refreshInspectedState() {
        inspectedState = !usesKenwood && viewedReceiverID != session.selectedDevice
            ? session.snapshot(forReceiver: viewedReceiverID) : nil
        inspectedStateReceiverID = viewedReceiverID
    }

    private func refreshTuningReadout() {
        let engine = ObjectIdentifier(radio as AnyObject)
        let settings = radio.settings()
        let next = ReceiverTuneReadout(frequency: settings.frequency, mode: settings.mode, program: settings.program)
        let changedEngine = tuningEngine != engine
        guard changedEngine || !frequencyFocused else { return }
        guard changedEngine || displayedTuning != next else { return }
        if changedEngine { frequencyFocused = false }
        tuningEngine = engine
        displayedTuning = next
        frequency = frequencyText(next.frequency)
        mode = next.mode
        hdProgram = next.program
        inputError = nil
    }

    private struct ReceiverTuneReadout: Equatable {
        let frequency: UInt32
        let mode: ReceiverMode
        let program: UInt32
    }

    private var sidebar: some View { ReceiverSidebar(layout: layout).equatable() }

    private var pinnedSection: some View {
        DisclosureGroup(isExpanded: $pinsExpanded) {
            if let error = pinRemovalError ?? session.pinError {
                Text(error).font(.caption).foregroundStyle(.orange).padding(.top, 6)
            }
            if session.pinnedStations.isEmpty && pinRemovalError == nil && session.pinError == nil {
                Text("Pin a scan result or radio channel to save it in this profile.")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.top, 6)
            } else if !session.pinnedStations.isEmpty {
                ScrollView {
                    VStack(spacing: 3) {
                        ForEach(session.pinnedStations) { station in
                            HStack(spacing: 8) {
                                Text(station.name).fontWeight(.medium).lineLimit(1)
                                if station.name != station.mode.rawValue {
                                    Text(station.mode.rawValue).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                Text(station.frequencyLabel).monospacedDigit()
                                Button("Tune") {
                                    if usesKenwood { tunePreset(station.frequency, mode: station.mode) }
                                    else { session.listen(station.frequency, mode: station.mode) }
                                }
                                .disabled(!canTunePreset(station.frequency, mode: station.mode))
                                .help("Listen to \(station.name) on \(station.frequencyLabel)")
                                Button("Edit") {
                                    pinToEdit = station
                                }
                                .help("Edit \(station.name)")
                                .accessibilityLabel("Edit pinned station \(station.name)")
                                Button {
                                    pinToRemove = station
                                    confirmingPinRemoval = true
                                } label: {
                                    Label("Remove Pin", systemImage: "trash").labelStyle(.iconOnly)
                                }
                                .help("Remove \(station.name)")
                                .accessibilityLabel("Remove pinned station \(station.name)")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .padding(.horizontal, 5)
                        }
                    }
                    .padding(.top, 4)
                }
                .frame(height: CGFloat(min(session.pinnedStations.count, 3)) * 26 + 4)
            }
        } label: {
            Label("Pinned Stations", systemImage: "pin.fill").font(.subheadline.weight(.semibold))
        }
        .padding(8)
        .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: 8))
    }

    private var tuningPin: PinnedStation? {
        guard let hz else { return nil }
        let mode = listeningMode(at: hz)
        var stationName = ""
        if state.running && state.tunedFrequency == hz && state.mode == mode {
            switch mode {
            case .broadcastFM: stationName = state.rds.station
            case .hdRadio: stationName = state.hd.station
            default: break
            }
        }
        stationName = stationName.trimmingCharacters(in: .whitespacesAndNewlines)
        return PinnedStation(frequency: hz, mode: mode, name: stationName.isEmpty ? mode.rawValue : stationName)
    }

    private var pinTuningButton: some View {
        let station = tuningPin
        let pinned = station.map { session.isPinned($0) } ?? false
        return Button(pinned ? "Pinned" : "Add to Pinned", systemImage: pinned ? "pin.fill" : "pin") {
            guard let station, !session.isPinned(station) else { return }
            session.togglePin(station)
            if layout == .studio { studioPinsVisible = true } else { pinsExpanded = true }
        }
        .disabled(station == nil || pinned)
        .help(pinned ? "This frequency and mode are already pinned" : "Save the entered frequency and selected mode")
    }

    private var foregroundActivityFrequency: UInt32? {
        if session.externalReceiverUsesListeningReceiver { return session.externalReceiverFrequency }
        return state.running && state.tunedFrequency > 0 ? state.tunedFrequency : nil
    }

    private var sdrActivityPanel: some View {
        let external = viewedExternal
        let isMonitor = external?.independentMonitor == true
        let activity = receiverBarActivity
        let snapshot = activity?.snapshot ?? viewedSnapshot
        let aircraftReceiver = activity?.band == .aircraft && external == nil ? activity?.receiver : nil
        let controls = layout == .studio ? $studioControlsVisible : $classicAircraftControlsVisible
        let showingGain = aircraftReceiver != nil && controls.wrappedValue
        let owner = external?.name ?? activity.map { scanPresentation($0.band).title }
        let receiving = external != nil ? external?.activity?.state.isReceiving == true : snapshot.receiving
        let phase = external?.activity?.state.label ?? (activity?.band == .ftDigital ? session.ftReceptionPhase.label
            : snapshot.streamFailure != nil ? "Stopped · Error" : external != nil ? "Starting" : receiving ? "Receiving" : snapshot.running ? "Starting" : "Stopped")
        return ScrollView {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(viewedReceiver?.name ?? "Receiver unavailable", systemImage: "cable.connector").font(.title2).lineLimit(1)
                Spacer()
                if aircraftReceiver != nil {
                    Toggle("Signal Controls", systemImage: "slider.horizontal.3", isOn: controls)
                        .toggleStyle(.button).fixedSize()
                        .help("Show or hide live aircraft gain controls")
                }
                compactReceiverSelector
            }
            if let aircraftReceiver, showingGain {
                let panel = AircraftSignalControls(session: session, receiver: aircraftReceiver)
                if layout == .studio { panel.studioPanel() }
                else { GroupBox { panel.padding(6) } }
            }
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: isMonitor ? 8 : 12) {
                    HStack {
                        Label(phase, systemImage: "circle.fill").foregroundStyle(receiving ? Color.green : Color.secondary).fixedSize()
                        if isMonitor, let owner { Text(owner).font(.headline).lineLimit(1).help(owner) }
                    }
                    if let frequency = external?.frequency ?? (snapshot.running ? snapshot.tunedFrequency : nil) {
                        Text("\(frequencyText(frequency)) MHz").font(.system(size: 30, weight: .medium, design: .monospaced))
                            .accessibilityLabel("Receiver frequency, read only")
                        Text(isMonitor ? "Read only · The dashed line marks the monitored channel."
                            : external == nil ? "Dial frequency · read only" : "RF capture center · read only")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let owner {
                        if !isMonitor { Text(owner).font(.headline) }
                        Text(external?.activity?.detail ?? activity.map { scanPresentation($0.band).status } ?? "Opening receiver…")
                            .foregroundStyle(.secondary)
                        if !isMonitor {
                            Text(aircraftReceiver == nil
                                ? "Manage reception and receiver controls in the owning window. Switching receivers here keeps all running sessions in place."
                                : "Adjust gain here or in Live Aircraft Map. Tracking stays on 1090 MHz when you switch receivers.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if let external {
                            HStack {
                                externalReceiverOpenButton(external.name)
                                if isMonitor { SkywaveHelpButton(.monitorLive, compact: true) }
                            }
                            if isMonitor {
                                MonitorListeningControls(session: session, owner: external.name, inDesk: true)
                            }
                        }
                    } else {
                        Text(snapshot.running ? "Receiving in Receiver Desk" : "No active session on this receiver.")
                        if let receiver = viewedReceiver {
                            let issue = session.deskSelectionIssue(receiver)
                            Button("Use in Receiver Desk") { session.selectDeskReceiver(receiver.id) }
                                .disabled(issue != nil)
                            if let issue { Text(issue).font(.callout).foregroundStyle(.secondary) }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                GroupBox("Receiver") {
                    VStack(alignment: .leading, spacing: 10) {
                        if !isMonitor {
                            LabeledContent("Status", value: phase)
                            if let owner { LabeledContent("Activity", value: owner) }
                            let frequencies = external?.activity?.frequencies ?? external?.frequency.map { [$0] }
                                ?? (snapshot.running ? [snapshot.tunedFrequency] : [])
                            ForEach(frequencies, id: \.self) { frequency in
                                Text("\(frequencyText(frequency)) MHz").monospacedDigit()
                            }
                        }
                        if let rate = external?.activity?.sampleRate ?? (snapshot.running ? snapshot.inputRate : nil) {
                            Text(String(format: "%.3f MS/s", Double(rate) / 1_000_000)).monospacedDigit()
                        }
                        if snapshot.running { Text(snapshot.mode.rawValue) }
                        ReceiverUSBPowerIndicator()
                        if let antenna = external?.activity?.antenna ?? snapshot.receiverAntenna {
                            LabeledContent("Antenna", value: antenna.label)
                        }
                        if let biasT = external?.activity?.biasT { LabeledContent("Bias-T", value: biasT ? "On" : "Off") }
                        if let gain = external?.activity?.gain ?? snapshot.receiverGain {
                            if viewedReceiver?.family == .sdrplay {
                                LabeledContent("LNA", value: gain.rspLNA.map(String.init) ?? "Default")
                                LabeledContent("IF gain", value: gain.rspAutomaticIF ? "Automatic" : "Manual")
                                if !gain.rspAutomaticIF { LabeledContent("IF reduction", value: "\(gain.rspIFReduction) dB") }
                            } else {
                                LabeledContent("Tuner gain", value: gain.rtlManualGain.map { String(format: "%.1f dB", Double($0) / 10) } ?? "Automatic")
                            }
                        } else if aircraftReceiver == nil {
                            Text("Gain settings not reported").font(.caption).foregroundStyle(.secondary)
                        }
                        if external?.activity?.rfOverload == true { Label("RF overload", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                        if external?.activity?.iqClipping == true {
                            Label("I/Q samples clipping", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        if !showingGain && external == nil && snapshot.rfOverload {
                            Label(viewedReceiver?.family == .sdrplay ? "Receiver overload" : "I/Q samples clipping", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        if !showingGain, let error = external?.activity?.gainError ?? snapshot.gainError { Text(error).foregroundStyle(.orange) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }.frame(width: 255)
            }
            let signal = external?.activity?.signal ?? (external == nil && snapshot.receiving
                ? ReceiverSignalPreview(bins: snapshot.spectrum, frame: snapshot.frame, sampleRate: snapshot.inputRate) : nil)
            ReceiverReadOnlySignalView(signal: signal,
                centerFrequency: signal?.centerFrequency ?? external?.frequency ?? (snapshot.running ? snapshot.tunedFrequency + snapshot.tunerOffset : nil),
                live: receiving, available: external == nil || isMonitor || external?.activity?.sharesSignal == true,
                dialFrequency: isMonitor ? external?.frequency : nil)
                .frame(height: 320)
                .id("\(viewedReceiverID):\(external?.id.uuidString ?? String(snapshot.tuneEpoch))")

        }.frame(maxWidth: .infinity, alignment: .topLeading)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func toggleListening() {
        guard !inspectingSDR, !session.listeningBusy else { return }
        if state.running, let device = session.listeningReceiver {
            if session.deskSession(for: device) != nil { session.stopDeskReceiver(device) }
            else { radio.stop() }
        }
        else if let hz {
            let mode = listeningMode(at: hz)
            if let issue = session.receptionIssue(hz, mode: mode) {
                inputError = issue
                return
            }
            inputError = nil
            session.clearReceiverRequestError()
            rows.removeAll()
            session.listen(hz, mode: mode)
            explorer?.requestID = session.tuneRequest?.id
        } else { showFrequencyError() }
    }

    private var modePicker: some View {
        Picker("Mode", selection: Binding<ReceiverMode?>(get: { explorer == nil ? mode : nil }, set: { choice in
            guard let value = choice else { beginExploring(); return }
            endExploring()
            if value == .shortwaveAM {
                // Change dial and decoder together when switching from another band.
                let dial = hz.flatMap { ReceiverMode.shortwaveRange.contains($0) ? $0 : nil } ?? 10_000_000
                if let issue = session.receptionIssue(dial, mode: value) {
                    inputError = issue
                    return
                }
                frequency = frequencyText(dial)
                radio.tune(dial, mode: value)
                inputError = nil
                session.clearReceiverRequestError()
            } else {
                radio.setMode(value)
            }
            mode = value
            hdProgram = 0
            radio.selectHDProgram(0)
        })) {
            Text("Explore").tag(nil as ReceiverMode?)
                .disabled(hunt.overnight.running || state.replaying)
            Divider()
            ForEach(ReceiverMode.allCases.filter { $0 != .adsb && $0 != .ais }) { option in
                Text(option.rawValue).tag(Optional(option))
            }
        }
    }

    private var tuningControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.listeningBusy ? "LISTENING FREQUENCY" : "FREQUENCY")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Group {
                        if session.listeningBusy {
                            let readout = foregroundActivityFrequency.map(frequencyText) ?? "—"
                            Text(readout)
                                .accessibilityLabel("Listening frequency in MHz")
                                .accessibilityValue(readout)
                                .padding(.leading, 5)
                        } else {
                            TextField("Frequency in MHz", text: $frequency)
                                .focused($frequencyFocused)
                                .labelsHidden()
                                .accessibilityLabel("Frequency in MHz")
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { tune() }
                        }
                    }
                    .font(.system(size: 32, weight: .medium, design: .monospaced))
                    .frame(width: 224, alignment: .leading)
                }
                Text("MHz").foregroundStyle(.secondary).padding(.bottom, 6)
                Button("Tune") { tune() }.padding(.bottom, 3)
                pinTuningButton.padding(.bottom, 3)
                Spacer()
                Button(state.running ? "Stop" : "Start", action: toggleListening)
                .buttonStyle(.borderedProminent)
                .disabled(!state.running && state.devices.isEmpty)
                .padding(.bottom, 3)
            }
            .disabled(session.listeningBusy)

            HStack(spacing: 10) {
                modePicker
                .frame(width: 248)
                .disabled(session.listeningBusy)
                Spacer()
                Button(state.replaying ? "Go Live" : "Replay", systemImage: state.replaying ? "forward.end" : "gobackward") {
                    if state.replaying { radio.goLive() }
                    else { radio.startReplay() }
                }
                .disabled(session.listeningBusy || session.muted || !state.running || state.replaySeconds == 0)
                .help("Replay up to 60 seconds of audio from this tuning")
                Button {
                    openWindow(id: "song-identification")
                } label: {
                    Label("Song Identification", systemImage: "music.note").labelStyle(.iconOnly)
                }
                .accessibilityLabel("Song Identification")
                .help("Open Song Identification")
                Toggle("Mute", isOn: $session.muted).toggleStyle(.button)
                Slider(value: $session.volume, in: 0...1) { Text("Volume") }
                    .frame(maxWidth: 160)
                Text("\(Int(session.volume * 100))%").monospacedDigit().frame(width: 38)
                playbackEqualizerButton
                compactReceiverSelector
                Button {
                    showingDetails.toggle()
                } label: {
                    Label("Receiver Details", systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
                }
                .accessibilityLabel("Receiver Details")
                .help("Receiver selection and diagnostics")
                .popover(isPresented: $showingDetails) { receiverDetails }
            }
            if signalControlsExpanded {
                HStack(spacing: 6) {
                    Picker("Tuning step", selection: Binding(get: { session.deskStep(for: mode) }, set: {
                        session.setDeskStep($0, for: mode)
                    })) {
                        ForEach(mode.deskSteps, id: \.self) { step in
                            Text(step < 1_000 ? "\(step) Hz" : ReceiverDeskControlsView.kilohertz(step)).tag(step)
                        }
                    }
                    .fixedSize()
                    Button("Tune Down", systemImage: "minus") { stepFrequency(direction: -1) }.labelStyle(.iconOnly)
                    Button("Tune Up", systemImage: "plus") { stepFrequency(direction: 1) }.labelStyle(.iconOnly)
                }
                .disabled(session.listeningBusy)
            }
        }
    }

    @ViewBuilder private var playbackEqualizerButton: some View {
        if let receiver = session.listeningReceiver {
            PlaybackEqualizerButton(equalizer: session.playbackEqualizer(for: receiver))
        }
    }

    private var receiverDetails: some View {
        VStack(alignment: .leading, spacing: 12) {
            if layout == .studio {
                StudioToolHeading(title: "Receiver Details", symbol: "radio", subtitle: session.listeningReceiver?.name ?? "Receiver Desk")
            } else { Text("Receiver Details").font(.headline) }
            HStack {
                compactReceiverSelector
                Button("Refresh") { session.refreshReceiverDiscovery() }
            }
            if session.listeningReceiver?.family == .sdrplay {
                Picker("Antenna input", selection: Binding(get: { session.selectedAntenna }, set: session.selectAntenna)) {
                    ForEach(ReceiverAntenna.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .disabled(state.running || session.scanning)
            }
            Toggle("Force Mono", isOn: $forceMono)
                .disabled(mode != .broadcastFM || session.listeningBusy)
                .onChange(of: forceMono) { _, value in radio.setForceMono(value) }
            if state.wideCaptureRate > 0 {
                Text(String(format: "Capture %.3f MS/s · Decoder %.3f MS/s",
                            Double(state.wideCaptureRate) / 1e6, Double(state.inputRate) / 1e6))
            } else {
                Text(String(format: "Sample rate %.3f MS/s", Double(state.inputRate) / 1e6))
            }
            if !state.audioDiagnostics.isEmpty { Text(state.audioDiagnostics) }
            if mode == .hdRadio, let lower = state.hd.lowerMER, let upper = state.hd.upperMER {
                Text(String(format: "Digital signal quality %.1f / %.1f dB", lower, upper))
                Text("Audio frames \(state.hd.audioFrames) · damaged \(state.hd.damagedFrames)")
            }
        }
        .padding(16)
        .frame(width: 360, alignment: .leading)
        .studioDetailCanvas(layout == .studio)
    }

    @ViewBuilder private var stationDetails: some View {
        if let explorer {
            ExploreListeningControls(current: ExploreAudio(mode),
                                     advice: explorer.analyzer.suggestion(pins: session.pinnedStations),
                                     choose: chooseExploreAudio)
                .disabled(state.replaying || hunt.overnight.running)
        } else if mode == .hdRadio {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(state.hd.station.isEmpty ? "HD Radio" : state.hd.station).font(.headline)
                    Text(state.running ? state.hd.status : "Stopped").foregroundStyle(.secondary)
                    Spacer()
                    Picker("Program", selection: Binding(get: { hdProgram }, set: { value in
                        hdProgram = value
                        radio.selectHDProgram(value)
                    })) {
                        ForEach(Array(Set(state.hd.programs + [hdProgram])).sorted(), id: \.self) { program in
                            Text("HD\(program + 1)").tag(program)
                        }
                    }
                    .frame(width: 150)
                }
                let track = [state.hd.artist, state.hd.title].filter { !$0.isEmpty }.joined(separator: " — ")
                if !track.isEmpty { Text(track).lineLimit(1).foregroundStyle(.secondary) }
            }
        } else if mode == .broadcastFM {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(state.rds.station.isEmpty ? "Broadcast FM" : state.rds.station).font(.headline)
                    Spacer()
                    if let pi = state.rds.pi { Text(String(format: "PI %04X", pi)).monospaced() }
                    if state.running {
                        Text(state.stereoLocked && !forceMono ? "Stereo" : "Mono")
                        Text(state.rds.receiving ? "RDS" : "Waiting for RDS")
                    }
                }
                if !state.rds.text.isEmpty {
                    Text(state.rds.text).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    private func scanPresentation(_ band: ScanBand) -> (title: String, status: String, progress: Double) {
        switch band {
        case .fm: ("FM scan", session.scanStatus, session.progress)
        case .am: ("AM scan", session.amStatus, session.amProgress)
        case .weather: ("HD weather search", session.weatherSearchStatus, session.weatherSearchProgress)
        case .noaaWeather(let channel): ("NOAA WX\(channel)", session.noaaWeatherStatus, 0)
        case .aviationWeather: ("Aviation WX", session.aviationWeatherStatus, 0)
        case .hfAviation: ("HF Aviation", session.hfAviationStatus, 0)
        case .pins: (session.backgroundScanReceiver.map { "Background scan · \($0.name)" } ?? "Pinned scan", session.pinScanStatus, 0)
        case .antenna: ("Antenna test", session.antennaStatus, session.antennaProgress)
        case .fullFM: ("Full FM sweep", session.fullFMStatus, session.fullFMProgress)
        case .cellular: ("Cellular sweep", session.cellularStatus, session.cellularProgress)
        case .aircraft: ("Aircraft tracking", session.aircraftStatus, 0)
        case .ais: ("Ship tracking", session.aisStatus, 0)
        case .wspr: ("WSPR reception", session.wsprReceiverStatus, 0)
        case .ftDigital: ("Digital mode reception", session.ftReceiverStatus, 0)
        case .navtex: ("NAVTEX reception", session.navtexReceiverStatus, 0)
        case .aprs: ("APRS reception", session.aprsStatus, 0)
        case .weatherFax: ("Weather fax reception", session.weatherFaxStatus, 0)
        case .rtty: ("RTTY reception", session.rttyStatus, 0)
        case .meshtastic: ("Meshtastic RF monitor", session.meshtasticStatus, 0)
        case .activity(let service): ("\(service.rawValue) activity monitor", session.activityStatus, 0)
        case .channel(let service): ("\(service) reception", session.channelSnapshot(owner: service).status, 0)
        }
    }

    private func scanBanner(_ band: ScanBand) -> some View {
        let (title, status, progress) = scanPresentation(band)
        let snapshot = session.snapshot(for: band)
        let receiving = ReceiverBarActivity(band: band, receiver: session.assignedReceiver(for: band),
                                           snapshot: snapshot).receiving
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(session.assignedReceiver(for: band).map { "\(title) · \($0.name)" } ?? title).font(.headline)
                Text(status).font(.caption).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .leading, spacing: 3) {
                Label(band == .ftDigital ? session.ftReceptionPhase.label : receiving ? (band.supportsIndependentReception ? "Receiving" : "Scanning") : "Starting",
                      systemImage: "circle.fill")
                    .font(.caption).foregroundStyle(receiving ? Color.green : Color.orange).fixedSize()
                    .help(receiving ? "The receiver is processing samples; decoded traffic may be quiet." : "Waiting for receiver samples.")
                if session.assignedReceiver(for: band) != nil { ReceiverUSBPowerIndicator() }
            }
            if snapshot.running, snapshot.tunedFrequency > 0 {
                Text("\(frequencyText(snapshot.tunedFrequency)) MHz").monospacedDigit().fixedSize()
            }
            if band == .hfAviation {
                Button("Open HF Aviation") { openWindow(id: "hf-aviation") }
                Button("Stop Listening", action: session.stopHFAviation)
            } else if band == .aviationWeather {
                Button("Open Aviation WX") { openWindow(id: "aviation-wx") }
                Button("Stop Listening", action: session.stopAviationWeather)
            } else if band == .aircraft {
                Button("Stop Tracking", action: session.stopAircraftTracking)
            } else if band == .ais {
                Button("Stop Tracking", action: session.stopAISTracking)
            } else if band == .wspr {
                Button("Stop WSPR", action: session.stopWSPRListening)
            } else if band == .ftDigital {
                Button("Stop Listening", action: session.stopFTListening)
            } else if band == .navtex {
                Button("Stop NAVTEX", action: session.stopNAVTEXListening)
            } else if band == .aprs {
                Button("Stop APRS", action: session.stopAPRSListening)
            } else if band == .weatherFax {
                Button("Stop Weather Fax", action: session.stopWeatherFax)
            } else if band == .rtty {
                Button("Stop RTTY", action: session.stopRTTY)
            } else if band == .meshtastic {
                Button("Stop Monitor", action: session.stopMeshtasticMonitor)
            } else if case .activity = band {
                Button("Stop Monitor", action: session.cancelScan)
            } else if case .channel = band {
                Button("Stop Listening", action: session.cancelScan)
            } else if case .noaaWeather(let channelID) = band {
                Button("Stop Listening") { session.stopNOAAWeather(channelID: channelID) }
            } else {
                if band != .pins {
                    ProgressView(value: progress).frame(width: 88).accessibilityLabel(title + " progress")
                }
                Button("Stop Scan", action: session.cancelScan)
            }
        }
        .padding(9)
        .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
    }

    private func kenwoodDigitalBanner(_ activity: KenwoodDigitalActivity) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(activity.title).font(.headline)
                Text(activity.status).font(.caption).lineLimit(1).help(activity.status)
            }
            Spacer()
            VStack(alignment: .leading, spacing: 3) {
                Label(activity.phase, systemImage: "circle.fill")
                    .font(.caption).foregroundStyle(activity.receiving ? Color.green : Color.orange).fixedSize()
                KenwoodBatteryIndicator(portID: activity.portID, current: activity.receiving && activity.owner != .dstar)
            }
            if let frequency = activity.frequency {
                Text("\(activity.tuningReadAt == nil ? "" : "Last read · ")\(frequencyText(frequency)) MHz \(activity.radioModeLabel ?? activity.modulation?.label ?? "Set on radio")")
                    .monospacedDigit().fixedSize()
                    .help(activity.tuningReadAt.map { "Read \($0.formatted(date: .abbreviated, time: .standard)); use Read Radio in D-STAR to refresh." } ?? "Verified receiver frequency")
            }
            if activity.owner == .dstar {
                Button("Stop") {
                    if let use = kenwoodUse.uses.first(where: { $0.portID == activity.portID && $0.owner == .dstar }) {
                        kenwoodUse.stop(use.id)
                    }
                }
            }
            Button(activity.owner.openLabel) { openWindow(id: activity.owner.windowID) }
        }
        .padding(9)
        .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
    }

    private func deskReceiverBanner(_ activity: DeskReceiverActivity) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Label("Mac Audio · \(activity.device.name)", systemImage: activity.muted ? "speaker.slash" : "speaker.wave.2")
                    .font(.headline)
                Text(activity.failed ? activity.detail : activity.muted ? "Muted on this Mac" : "Playing on this Mac")
                    .font(.caption).lineLimit(1).help(activity.detail)
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 3) {
                Text("\(frequencyText(activity.frequency)) MHz").monospacedDigit()
                Text(activity.mode.rawValue).font(.caption).foregroundStyle(.secondary)
            }.fixedSize()
            Label(activity.failed ? "Stopped · Error" : activity.receiving ? "Receiving" : "Starting", systemImage: "circle.fill")
                .font(.caption).foregroundStyle(activity.failed ? Color.red : activity.receiving ? Color.green : Color.orange).fixedSize()
            Button("Stop") { session.stopDeskReceiver(activity.device) }.help("Stop only this receiver's Desk playback.")
        }
        .padding(9)
        .background(.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private func phoneReceiverBanner(_ activity: PhoneReceiverActivity) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Label("iPhone Remote · \(activity.device.name)", systemImage: "iphone").font(.headline)
                Text(activity.audience).font(.caption).lineLimit(1).help(activity.audience)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 3) {
                Label(RemoteThroughput.label(activity.bytesPerSecond), systemImage: "arrow.up")
                    .monospacedDigit()
                Text("To iPhone").font(.caption).foregroundStyle(.secondary)
            }.fixedSize().help(activity.throughputHelp)
            VStack(alignment: .trailing, spacing: 3) {
                Text("\(frequencyText(activity.frequency)) MHz").monospacedDigit()
                Text(activity.mode).font(.caption).foregroundStyle(.secondary)
            }.fixedSize()
            Label(activity.receiving ? "Receiving" : "Starting", systemImage: "circle.fill")
                .font(.caption).foregroundStyle(activity.receiving ? Color.green : Color.orange).fixedSize()
        }
        .padding(9)
        .background(.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private func usbAPRSBanner(_ activity: APRSSerialActivity) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(activity.title).font(.headline)
                Text(activity.status).font(.caption).lineLimit(1).help(activity.status)
            }
            Spacer()
            VStack(alignment: .leading, spacing: 3) {
                Label(activity.isConnected ? "Connected" : "Connecting", systemImage: "circle.fill")
                    .font(.caption).foregroundStyle(activity.isConnected ? Color.green : Color.orange).fixedSize()
                if let portID = activity.kenwoodPortID { KenwoodBatteryIndicator(portID: portID) }
            }
            KenwoodPacketReadbackView(activity: activity)
            Text("\(activity.packetCount) packets").font(.caption.monospacedDigit())
            Button("Open APRS Map") {
                if activity.kenwoodPortID != nil {
                    session.selectKenwoodAPRSForDisplay(preferred: activity.source)
                }
                openWindow(id: activity.kenwoodPortID == nil ? "aprs-map" : "kenwood-aprs")
            }
        }
        .padding(9)
        .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
    }

    private func kenwoodBluetoothBanner(_ activity: MacKenwoodBluetoothActivity) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("APRS · Kenwood Bluetooth").font(.headline)
                Text(activity.status).font(.caption).lineLimit(1).help(activity.status)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text("\(activity.stations) stations · \(activity.packets) packets").font(.caption.monospacedDigit())
            Label(activity.phase, systemImage: "circle.fill").font(.caption)
                .foregroundStyle(activity.connected ? Color.green : .orange).fixedSize()
            Button("Stop") { session.kenwoodBluetoothAPRS.stop() }.disabled(activity.phase == "Stopping")
            Button("Open APRS Map") {
                session.selectKenwoodAPRSForDisplay(preferred: .kenwoodBluetooth)
                openWindow(id: "kenwood-aprs")
            }
        }.padding(9).background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
    }

    private func externalReceiverBanner(_ name: String) -> some View {
        let reservation = session.externalReservation(for: name)
        let activity = reservation?.activity
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text((reservation?.device).map { "\(name) · \($0.name)" } ?? name).font(.headline)
                if let activity { Text(activity.detail).font(.caption).lineLimit(1).help(activity.detail) }
                if reservation?.usesListeningReceiver == true && reservation?.independentMonitor != true {
                    Text("Stop reception in that window to resume here.").font(.caption)
                }
            }
            Spacer()
            VStack(alignment: .leading, spacing: 3) {
                if let activity {
                    Label(activity.state.label, systemImage: "circle.fill")
                        .font(.caption).fixedSize()
                        .foregroundStyle(activity.state.isReceiving ? Color.green : activity.state == .failed ? Color.red : Color.orange)
                }
                if activity?.state.isReceiving == true {
                    if activity?.rfOverload == true { Label("RF overload", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange) }
                    if activity?.iqClipping == true { Label("I/Q clipping", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange) }
                }
                if reservation?.device != nil { ReceiverUSBPowerIndicator() }
            }
            if let activity {
                if let first = activity.frequencies.min(), let last = activity.frequencies.max() {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(first == last ? "\(frequencyText(first)) MHz" : "\(frequencyText(first))–\(frequencyText(last)) MHz")
                            .monospacedDigit()
                        if activity.frequencies.count > 1 {
                            Text("\(activity.frequencies.count) channels").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize()
                    .help("Monitored channels: " + activity.frequencies.map { "\(frequencyText($0)) MHz" }.joined(separator: ", "))
                }
            } else if let frequency = reservation?.frequency {
                Text("\(frequencyText(frequency)) MHz").monospacedDigit().fixedSize()
            }
            externalReceiverOpenButton(name)
        }
        .padding(9)
        .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func externalReceiverOpenButton(_ name: String) -> some View {
        if session.externalReservation(for: name)?.independentMonitor == true {
            Button("Manage Plan") {
                let manager = session.activityMonitors
                manager.request = .init(planID: manager.plans.first { $0.owner == name }?.id)
                openWindow(id: "background-monitoring")
            }
            Button("Pause") { _ = session.activityMonitors.pauseMonitor(named: name) }
                .help("Pause this plan until you enable it again in Background Monitoring.")
        } else if name == AviationDataMode.acars.name {
            Button("Open ACARS Inbox") { openWindow(id: "acars-inbox") }
        } else if name == AviationDataMode.datalink.name {
            Button("Open Aircraft Data Inbox") { openWindow(id: "vdl-inbox") }
        } else if name == AviationDataMode.weather.name {
            Button("Open Cockpit Weather") { openWindow(id: "uat-weather") }
        } else if name == WeatherSensorReceiver.receiverOwner {
            Button("Open Backyard Sensors") { openWindow(id: "weather-sensors") }
        } else if name == "GNSS Lab" {
            Button("Open GNSS Lab") { openWindow(id: "gps-lab") }
        } else if name == "Weather Balloon Tracker" {
            Button("Open Balloon Tracker") { openWindow(id: "balloon-tracker") }
        } else if name == "GOES Satellite Weather" {
            Button("Open GOES Weather") { openWindow(id: "goes-weather") }
        } else if name == "Broadcast TV" {
            Button("Open Broadcast TV") { openWindow(id: "broadcast-tv") }
        }
    }

    private var spectrumPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("View", selection: $spectrumDisplay) {
                    ForEach(SpectrumDisplay.allCases, id: \.self) { view in
                        Text(view.rawValue).tag(view)
                    }
                }
                .frame(width: 250)
                if spectrumDisplay == .live {
                    WaterfallDetectionControls(enabled: $hunt.enabled, sensitivity: $hunt.sensitivity,
                                               detector: Binding(get: { detector }, set: { value in
                                                   detector = value
                                                   hunt.stream.detector = value
                                               }), locked: hunt.overnight.running) { signal in
                        inspectDetection(signal, detector: detector, live: true)
                    }
                }
                Spacer(minLength: 0)
                if mode == .shortwaveAM && spectrumDisplay == .live {
                    Button("Shortwave Guide", systemImage: "radio") { openWindow(id: "shortwave-guide") }
                        .help("Choose Tuned Frequency in the guide to see broadcasts on this dial.")
                }
                if spectrumDisplay == .fullFM {
                    Button("Refresh Full Band", action: session.refreshFullFMSpectrum)
                        .buttonStyle(.borderedProminent)
                        .disabled(session.scanning)
                } else {
                    Toggle("Signal Controls", systemImage: "slider.horizontal.3", isOn: $signalControlsExpanded)
                        .toggleStyle(.button)
                        .disabled(!liveBandExpanded)
                }
            }
            if spectrumDisplay == .fullFM {
                fullFMSpectrumPanel
            } else {
                spectrumToolbar
                if liveBandExpanded && signalControlsExpanded {
                    GeometryReader { geometry in
                        if geometry.size.width >= 820 {
                            HStack(alignment: .top, spacing: 12) {
                                signalDisplays(compact: geometry.size.height < 350)
                                signalControls(docked: false).frame(width: 255)
                            }
                        } else {
                            VStack(spacing: 8) {
                                signalDisplays(compact: true)
                                signalControls(docked: true).frame(height: min(126, max(0, geometry.size.height * 0.4)))
                            }
                        }
                    }
                } else if liveBandExpanded {
                    GeometryReader { geometry in
                        signalDisplays(compact: geometry.size.height < 350)
                    }
                } else {
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var spectrumToolbar: some View {
        let tuned = state.running && state.tunedFrequency > 0 && spectrumTrace.noiseFloor != nil
        return SpectrumToolbar(title: "Band", expanded: $liveBandExpanded, spectrumRange: $spectrumRange,
                               spectrumSmoothing: $spectrumSmoothing) {
            HStack(spacing: 8) {
                SpectrumReadouts(frequencyLabel: tuned ? "\(frequencyText(state.tunedFrequency)) MHz" : nil,
                                 noiseFloor: tuned ? spectrumTrace.noiseFloor : nil,
                                 rfOverload: tuned ? state.rfOverload : nil, cpuCores: cpuMeter.cores)
                peakReadout
            }
        }
    }

    private func signalControls(docked: Bool) -> some View {
        ReceiverDeskControlsView(session: session, state: state, mode: mode,
                                 frequency: state.running ? state.tunedFrequency : hz ?? 0, docked: docked)
    }

    private var fullFMSpectrumPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("FM broadcast band · 88–108 MHz").font(.headline)
            Text("Refresh sweeps the band once. Listening pauses during the sweep and resumes afterward.")
                .font(.caption).foregroundStyle(.secondary)
            if let sweep = session.fullFMSpectrum {
                SpectrumView(bins: sweep.bins)
                    .frame(minHeight: layout == .studio ? 75 : 235, maxHeight: .infinity)
                    .accessibilityLabel("Full FM spectrum snapshot, 88 to 108 MHz")
                HStack {
                    Text("88 MHz")
                    Spacer()
                    Text("93")
                    Spacer()
                    Text("98")
                    Spacer()
                    Text("103")
                    Spacer()
                    Text("108 MHz")
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Text("Captured \(sweep.capturedAt.formatted(date: .omitted, time: .standard)) · \(sweep.duration.formatted(.number.precision(.fractionLength(1)))) s sweep · relative dBFS")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ContentUnavailableView("No FM Snapshot", systemImage: "waveform",
                                       description: Text("Choose Refresh Full Band to capture the entire FM broadcast band."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if session.activeBand != .fullFM {
                Text(session.fullFMStatus).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var supportsWideCaptureDisplay: Bool { layout == .studio && explorer == nil }
    private var showsWideCapture: Bool { supportsWideCaptureDisplay && !wideCapture.rows.isEmpty }
    private var displayedTrace: ReceiverSpectrumTrace { showsWideCapture ? wideCapture.trace : spectrumTrace }
    @ViewBuilder private var peakReadout: some View {
        if state.receiving, let peak = displayedTrace.livePeak() {
            SpectrumPeakReadout(peak: peak)
                .id(state.tuneEpoch)
                .id(showsWideCapture)
        }
    }

    private var wideWaterfall: Bool {
        supportsWideCaptureDisplay && !(frozenWaterfall?.wideRows ?? wideCapture.rows).isEmpty
    }
    private var decoderRows: [[Float]] {
        explorer == nil && hunt.enabled && !hunt.stream.rows.isEmpty ? hunt.stream.rows : rows
    }
    private var displayedRows: [[Float]] {
        if wideWaterfall { return frozenWaterfall?.wideRows ?? wideCapture.rows }
        return frozenWaterfall?.rows ?? decoderRows
    }

    private func deskSpectrum(viewport: WaterfallViewport?, compact: Bool) -> some View {
        let trace = displayedTrace
        let rate = showsWideCapture ? state.wideCaptureRate : state.inputRate
        let span = viewport?.span ?? Double(rate)
        let position = viewport?.position(of: Double(state.tunedFrequency)) ?? (0.5 - Double(state.tunerOffset) / max(1, span))
        let tuned = state.receiving && (0...1).contains(position) ? position : nil
        let passband = tuned.flatMap { spectrumPassband(at: $0, span: span) }
        let detail = explorer != nil && !state.exploreSpectrum.isEmpty ? state.exploreSpectrum :
            (state.activitySpectrum.isEmpty ? state.spectrum : state.activitySpectrum)
        let useDetail = viewport?.usesDecoderDetail == true ||
            (!showsWideCapture && span < Double(rate) / 2 && detail.count > trace.bins.count)
        let bins = state.running ? (useDetail ? detail : trace.bins) : []
        let levels = spectrumRange.limits(noiseFloor: trace.noiseFloor, peak: bins.max())
        let broadcast = state.mode == .broadcastFM || state.mode == .hdRadio
        let sweep = broadcast && viewport?.isOverview == true ? session.fullFMSpectrum : nil
        return VStack(alignment: .leading, spacing: 5) {
            SpectrumView(bins: bins, tuningPosition: tuned, passband: passband, levels: levels,
                         viewport: viewport, sweep: sweep)
                .overlay { if showsWideCapture, let viewport { WideCaptureEdges(viewport: viewport) } }
                .overlay {
                    if controlsShown, let passband, let tuned, state.mode == .broadcastFM {
                        filterHandles(passband, center: tuned, span: span)
                    }
                }
                .frame(minHeight: compact ? 0 : 125, maxHeight: .infinity)
                .accessibilityLabel("Live spectrum, relative dBFS")
            HStack {
                if state.running, rate > 0, state.tunedFrequency > 0 {
                    if let viewport {
                        Text(String(format: "%.3f MHz", viewport.visible.lowerBound / 1e6))
                        Spacer()
                        if viewport.isOverview {
                            Text(String(format: "Live %.3f MHz", (viewport.sampled.upperBound - viewport.sampled.lowerBound) / 1e6))
                                .foregroundStyle(StudioDeskColors.highlight)
                            if let sweep {
                                Text("Gray · FM sweep \(sweep.capturedAt.formatted(date: .omitted, time: .shortened))")
                            } else if broadcast {
                                Button("Full FM snapshot") { spectrumDisplay = .fullFM }
                                    .help("View Full FM. Only Refresh starts a sweep and pauses listening.")
                            }
                        } else if showsWideCapture {
                            Text("Wide Capture · \(frequencyText(state.tunedFrequency)) MHz tuned")
                                .foregroundStyle(StudioDeskColors.highlight)
                        } else {
                            Text("\(frequencyText(state.tunedFrequency)) MHz tuned")
                        }
                        Spacer()
                        Text(String(format: "%.3f MHz", viewport.visible.upperBound / 1e6))
                    } else {
                        Text("\(frequencyText(state.tunedFrequency)) MHz tuned · \(Double(rate) / 1e6, specifier: "%.3f") MHz span")
                    }
                } else {
                    Text(state.devices.isEmpty ? "Connect a receiver and refresh the device list." : "Start the receiver to see the live signal.")
                }
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func signalDisplays(compact: Bool = false) -> some View {
        let reference = frozenWaterfall?.snapshot ?? state
        let wide = wideWaterfall
        let primary = displayedRows
        let detail = frozenWaterfall?.rows ?? decoderRows
        let rate = wide ? reference.wideCaptureRate : reference.inputRate
        // Discovery's optional watch range belongs to the decoder. Keep that
        // watch running without letting it crop or off-center Wide Capture.
        let watchRange = frozenWaterfall == nil
            ? (hunt.enabled && hunt.range?.fits(reference) == true ? hunt.range : nil)
            : frozenWaterfall?.range
        let viewport = WaterfallViewport(frequency: reference.tunedFrequency,
                                         offset: reference.tunerOffset, rate: rate,
                                         mode: reference.mode, bins: primary.first?.count ?? 0, zoom: waterfallZoom,
                                         customRange: wide ? nil : watchRange,
                                         exploreRange: explorer == nil ? nil : tuningRange, receiverRange: tuningRange,
                                         detailBins: wide && !reference.activitySpectrum.isEmpty ? (detail.first?.count ?? 0) : 0)
        let displayed = viewport?.usesDecoderDetail == true ? detail : primary
        // A frozen waterfall may belong to an earlier tuning. Never relabel a new live spectrum with its old coordinates.
        let liveRate = showsWideCapture ? state.wideCaptureRate : state.inputRate
        let sameTuning = reference.tunedFrequency == state.tunedFrequency && reference.mode == state.mode
            && rate == liveRate && reference.tunerOffset == state.tunerOffset
        let spectrumViewport = sameTuning ? viewport : WaterfallViewport(frequency: state.tunedFrequency,
            offset: state.tunerOffset, rate: liveRate, mode: state.mode, bins: displayedTrace.bins.count,
            zoom: waterfallZoom, receiverRange: tuningRange)
        return VStack(alignment: .leading, spacing: 5) {
            if showsWideCapture, state.wideCaptureRate == RadioSnapshot.rspWideCaptureRate,
               spectrumViewport?.wideCaptureEdges.isEmpty == false {
                Label("Amber edges have reduced sensitivity", systemImage: "waveform")
                    .font(.caption).foregroundStyle(.orange)
                    .help("The SDRplay samples 10 MHz through an 8 MHz filter. The outer 1 MHz on each side may show weaker signals.")
            }
            deskSpectrum(viewport: spectrumViewport, compact: compact)
            HStack {
                Text("Waterfall").font(.headline)
                if frozenWaterfall != nil { Text("Frozen").font(.caption).foregroundStyle(.orange) }
                Spacer()
                if let waterfallPin {
                    Text(waterfallPin.frequencyLabel).font(.caption.monospacedDigit())
                    StationPinButton(session: session, station: waterfallPin)
                }
                if let viewport {
                    Text(viewport.span >= 1e6 ? String(format: "%.3f MHz", viewport.span / 1e6)
                                              : String(format: "%.1f kHz", viewport.span / 1_000)).font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button {
                        waterfallZoom = viewport.zoomFactor(multiplier: 2)
                    } label: {
                        Label("Zoom Out", systemImage: "minus.magnifyingglass").labelStyle(.iconOnly)
                    }
                    .help("Zoom out on both plots. The band overview highlights the live capture and marks pinned frequencies.")
                    .disabled(viewport.span >= viewport.maximumSpan - 0.01)
                    Button {
                        waterfallZoom = viewport.zoomFactor(multiplier: 0.5)
                    } label: {
                        Label("Zoom In", systemImage: "plus.magnifyingglass").labelStyle(.iconOnly)
                    }
                    .help("Zoom in on the spectrum and waterfall")
                    .disabled(viewport.span <= viewport.minimumSpan + 0.01)
                    Button("Fit") { waterfallZoom = 1 }
                        .help("Return to the captured service range")
                        .disabled(viewport.isFit)
                }
                Button {
                    identifyWaterfall(at: Double(reference.tunedFrequency))
                } label: {
                    Label("Identify Signal", systemImage: "waveform").labelStyle(.iconOnly)
                }
                .help("Identify Signal at the dial frequency. Right-click a trace to inspect it without tuning.")
                .disabled(displayed.isEmpty || session.listeningBusy)
                Button(frozenWaterfall == nil ? "Freeze" : "Resume") {
                    if frozenWaterfall != nil { frozenWaterfall = nil }
                    else { frozenWaterfall = FrozenWaterfall(snapshot: state, rows: decoderRows, wideRows: wide ? primary : [],
                        detections: detector, hints: hunt.hints,
                        range: hunt.enabled && hunt.range?.fits(state) == true ? hunt.range : nil) }
                }
                .disabled(frozenWaterfall == nil && (rows.isEmpty || session.listeningBusy))
                .controlSize(.small)
                SkywaveHelpButton(.waterfall, status: frozenWaterfall != nil
                    ? "The picture is frozen. Right-click a trace to inspect its frequency or choose Resume to follow live signals."
                    : rows.isEmpty ? "Freeze and Identify need a waterfall frame. Start live listening in Receiver Desk."
                    : wide ? "Click a station to tune. Right-click to inspect. Detection boxes use the narrower decoder signal."
                    : "Right-click a trace to inspect it in place. An ordinary click outside a detection can move the dial.", compact: true)
            }
            .padding(.top, 3)
            if let viewport { waterfallScale(viewport: viewport) }
            GeometryReader { geometry in
                if let viewport {
                    let displayDetector = frozenWaterfall?.detections ?? detector
                    let marks = hunt.enabled ? WaterfallMark.layout(displayDetector, viewport: viewport, size: geometry.size, hints: frozenWaterfall?.hints ?? hunt.hints) : []
                    WaterfallView(rows: displayed, horizontalRange: viewport.normalized, plot: viewport.plot,
                                  maximumColumns: wide ? 1024 : 256)
                        .overlay { if wide { WideCaptureEdges(viewport: viewport) } }
                        .overlay {
                            if viewport.isOverview {
                                DeskBandGuide(viewport: viewport, pins: session.pinnedStations)
                                    .allowsHitTesting(false)
                            }
                        }
                        .overlay { if !marks.isEmpty { WaterfallMarkers(marks: marks) } }
                        .modifier(WideCaptureHover(viewport: viewport, size: geometry.size,
                                              rows: wide && frozenWaterfall == nil ? displayed : [],
                                              reference: reference, step: session.deskStep(for: reference.mode)))
                        .overlay {
                            SignalInspectionMenu { x in
                                let frequency = viewport.sampled.lowerBound + x * (viewport.sampled.upperBound - viewport.sampled.lowerBound)
                                identifyWaterfall(at: frequency)
                            }
                            .frame(width: geometry.size.width * (viewport.plot.upperBound - viewport.plot.lowerBound))
                            .position(x: geometry.size.width * (viewport.plot.lowerBound + viewport.plot.upperBound) / 2,
                                      y: geometry.size.height / 2)
                        }
                        .contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded { tap in
                            guard geometry.size.width > 0, geometry.size.height > 0 else { return }
                            if !wide || frozenWaterfall != nil, let signal = WaterfallMark.hit(tap.location, in: marks) {
                                inspectDetection(signal, detector: displayDetector, live: frozenWaterfall == nil)
                                return
                            }
                            tuneWaterfall(x: tap.location.x / geometry.size.width, y: tap.location.y / geometry.size.height,
                                          viewport: viewport)
                        })
                } else if !displayed.isEmpty {
                    Text("The tuned frequency is outside the waterfall range for this mode.")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    WaterfallView(rows: [])
                }
            }
            .frame(minHeight: compact ? 0 : 145, maxHeight: .infinity)
            .overlay(alignment: .bottomLeading) {
                if hunt.enabled && frozenWaterfall == nil, let event = hunt.banner {
                    Button { openWindow(id: "signal-discovery") } label: {
                        Label(event.message, systemImage: "bell.fill").font(.callout).lineLimit(1)
                    }.buttonStyle(.borderedProminent).padding(6)
                }
            }
            .accessibilityLabel("Signal history, newest at the top")
            .help(wide && frozenWaterfall == nil ? "Click to tune to the indicated frequency. Right-click to inspect. Detection boxes cover the decoder’s narrower span." :
                  hunt.enabled ? "Click a mint live box or orange past box to inspect. Click elsewhere to tune." :
                  "Click a signal to tune. Freeze holds the waterfall for inspection.")
        }
    }

    private var controlsShown: Bool {
        layout == .studio ? studioControlsVisible && !studioSignalID && !studioMaximized : signalControlsExpanded
    }

    private func spectrumPassband(at tuningPosition: Double, span: Double) -> ClosedRange<Double>? {
        guard controlsShown, !session.listeningBusy, state.inputRate > 0,
              let bandwidth = session.deskBandwidth(for: state.mode)
                ?? state.mode.defaultDeskBandwidth(at: state.tunedFrequency) else { return nil }
        let rate = span
        if let sideband = state.mode.sideband {
            let band = sideband.passband(width: bandwidth)
            return (tuningPosition + Double(band.lowerBound) / rate)...(tuningPosition + Double(band.upperBound) / rate)
        }
        let halfWidth = Double(bandwidth) / (2 * rate)
        return (tuningPosition - halfWidth)...(tuningPosition + halfWidth)
    }

    private func filterHandles(_ passband: ClosedRange<Double>, center: Double, span: Double) -> some View {
        GeometryReader { geometry in
            ForEach([false, true], id: \.self) { upperEdge in
                let edge = upperEdge ? passband.upperBound : passband.lowerBound
                Color.clear
                    .frame(width: 14, height: geometry.size.height)
                    .contentShape(Rectangle())
                    .position(x: edge * geometry.size.width, y: geometry.size.height / 2)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("receiverDeskSpectrum"))
                        .onChanged { value in
                            guard geometry.size.width > 0, let range = state.mode.deskFilterRange else { return }
                            let width = abs(value.location.x / geometry.size.width - center) * span * 2
                            let rounded = Int((width / 5_000).rounded()) * 5_000
                            let bandwidth = max(range.lowerBound, min(range.upperBound, rounded))
                            if session.deskBandwidth(for: state.mode) != bandwidth {
                                session.setDeskBandwidth(bandwidth, for: state.mode)
                            }
                        })
                    .help("Drag to resize the FM channel filter.")
                    .allowsHitTesting((0...1).contains(edge))
                    .accessibilityHidden(true)
            }
        }
        .coordinateSpace(name: "receiverDeskSpectrum")
    }

    private func waterfallScale(viewport: WaterfallViewport) -> some View {
        GeometryReader { geometry in
            ForEach(0...4, id: \.self) { tick in
                let fraction = Double(tick) / 4
                let frequency = viewport.frequency(at: fraction)
                let decimals = viewport.span < 40_000 ? 5 : 3
                let alignment: HorizontalAlignment = tick == 0 ? .leading : tick == 4 ? .trailing : .center
                VStack(alignment: alignment, spacing: 2) {
                    Text(String(format: "%.*f MHz", decimals, frequency / 1_000_000))
                        .fixedSize()
                    Rectangle()
                        .fill(.secondary.opacity(0.6))
                        .frame(width: 1, height: 4)
                        .accessibilityHidden(true)
                }
                .frame(width: tick == 0 || tick == 4 ? geometry.size.width : nil,
                       alignment: tick == 0 ? .leading : tick == 4 ? .trailing : .center)
                .position(x: tick == 0 || tick == 4 ? geometry.size.width / 2 : geometry.size.width * fraction,
                          y: geometry.size.height / 2)
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .frame(height: 22)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Waterfall frequency scale")
    }

    private func inspectDetection(_ signal: WaterfallSignal, detector: WaterfallDetector, live: Bool) {
        SignalIDDesk.shared.inspectDetection(session, signal: signal, measurements: detector.measurement(for: signal), live: live)
        presentSignalID()
    }

    private func identifyWaterfall(at frequency: Double) {
        var snapshot = frozenWaterfall?.snapshot ?? state
        // Analysis consumes decoder IQ. A frequency in the wider display may
        // only have history; never analyze it at the decoder's sample rate.
        let center = Double(snapshot.tunedFrequency) + Double(snapshot.tunerOffset)
        let radius: Double = snapshot.mode == .broadcastFM || snapshot.mode == .hdRadio ? 110_000 : 12_500
        let usable = WaterfallViewport.decoderPassbandRadius(mode: snapshot.mode, captureRate: snapshot.wideCaptureRate)
        let outsideDecoder = abs(frequency - center) + radius > usable
        let historyOnly = wideWaterfall && outsideDecoder
        if historyOnly {
            snapshot.inputRate = snapshot.wideCaptureRate
            snapshot.spectrum = snapshot.wideSpectrum
        }
        let rows = historyOnly ? displayedRows : (frozenWaterfall?.rows ?? decoderRows)
        SignalIDDesk.shared.inspect(session, snapshot: snapshot, rows: rows,
                                    frequency: frequency, frozen: historyOnly || frozenWaterfall != nil,
                                    capturedAt: frozenWaterfall?.capturedAt ?? .now)
        presentSignalID()
    }

    private func presentSignalID() {
        if layout == .studio && !usesKenwood && !inspectingSDR && readOnlyRadioPanel == nil {
            studioMaximized = false
            studioSignalID = true
            studioControlsVisible = true
        } else {
            openWindow(id: "signal-id")
        }
    }

    private func tuneWaterfall(x: CGFloat, y: CGFloat, viewport: WaterfallViewport) {
        guard !session.listeningBusy, (0..<1).contains(x), (0..<1).contains(y) else { return }
        let reference = frozenWaterfall?.snapshot ?? state
        let history = viewport.usesDecoderDetail ? (frozenWaterfall?.rows ?? decoderRows) : displayedRows
        let row = Int(y * 100)
        guard history.indices.contains(row), let frequency = viewport.station(at: x, bins: history[row],
            mode: reference.mode, tuned: reference.tunedFrequency, step: session.deskStep(for: reference.mode),
            wide: wideWaterfall, exploring: explorer != nil), tuningRange.contains(frequency) else { return }
        if let explorer {
            guard !hunt.overnight.running, !state.replaying else { return }
            let decoder = listeningMode(at: frequency)
            if let issue = session.receptionIssue(frequency, mode: decoder) { inputError = issue; return }
            inputError = nil
            waterfallPin = PinnedStation(frequency: frequency, mode: decoder, name: "Waterfall signal")
            session.listen(frequency, mode: decoder)
            explorer.requestID = session.tuneRequest?.id
            return
        }
        tuneWaterfallChannel(frequency, reference: reference)
    }

    private func tuneWaterfallChannel(_ frequency: UInt32, reference: RadioSnapshot) {
        guard tuningRange.contains(frequency) else { return }
        if let issue = session.receptionIssue(frequency, mode: reference.mode) { inputError = issue; return }
        inputError = nil
        if wideWaterfall {
            if frozenWaterfall == nil && waterfallZoom < 1 { waterfallZoom = 1 }
            if reference.mode == .hdRadio && state.tunedFrequency != frequency { radio.selectHDProgram(0) }
        }
        let station = PinnedStation(frequency: frequency, mode: reference.mode, name: "Waterfall signal")
        waterfallPin = station
        session.listen(frequency, mode: station.mode)
    }

    private var receiverBarActivity: ReceiverBarActivity? {
        guard let band = session.receiverActivities.first(where: { session.assignedReceiver(for: $0)?.id == viewedReceiverID }) else { return nil }
        return ReceiverBarActivity(band: band, receiver: session.assignedReceiver(for: band), snapshot: session.snapshot(for: band))
    }

    private func receiverStatusBar(activity: ReceiverBarActivity?) -> some View {
        let reservation = viewedExternal
        let external = reservation != nil
        let externalActivity = reservation?.activity
        let snapshot = activity?.snapshot ?? viewedSnapshot
        let receiving = external ? externalActivity?.state.isReceiving == true : (activity?.receiving ?? snapshot.receiving)
        let tuned = external ? reservation?.frequency : receiving ? snapshot.tunedFrequency : nil
        let receiver = reservation?.device ?? activity?.receiver ?? viewedReceiver
        let issue = inspectingSDR ? nil : inputError ?? session.receiverRequestError

        let receptionStatus: String
        let statusColor: Color
        if external {
            receptionStatus = externalActivity?.state.label ?? "In use"
            statusColor = receiving ? .green : externalActivity?.state == .failed ? .red : .orange
        } else if activity?.band == .ftDigital {
            receptionStatus = session.ftReceptionPhase.label
            statusColor = session.ftReceptionPhase == .receiving ? .green : .orange
        } else if let activity, activity.band.isWeatherVoiceReception {
            (receptionStatus, statusColor) = receiving ? ("Live", .green) : ("Starting", .orange)
        } else if let activity {
            (receptionStatus, statusColor) = receiving && activity.band.supportsIndependentReception ? ("Receiving", .green) : ("Monitoring", .orange)
        } else if !inspectingSDR && session.listeningBusy {
            (receptionStatus, statusColor) = ("Monitoring", .orange)
        } else if receiving {
            (receptionStatus, statusColor) = ("Live", .green)
        } else if snapshot.running {
            (receptionStatus, statusColor) = ("Starting", .orange)
        } else if snapshot.streamFailure != nil {
            (receptionStatus, statusColor) = ("Stopped · Error", .red)
        } else {
            (receptionStatus, statusColor) = ("Stopped", .secondary)
        }

        return HStack(spacing: 12) {
            Label(receiver?.name ?? "No receiver detected", systemImage: "cable.connector")
            Label(receptionStatus, systemImage: "circle.fill")
                .foregroundStyle(statusColor)
                .fixedSize()
            if let tuned {
                Text("\(frequencyText(tuned)) MHz")
                    .monospacedDigit()
                    .fixedSize()
                    .help("Tuned frequency")
            }
            if receiving, !external, snapshot.wideCaptureRate > 0 {
                Text(String(format: "Capture %.3f MS/s · Decoder %.3f MS/s",
                            Double(snapshot.wideCaptureRate) / 1e6, Double(snapshot.inputRate) / 1e6))
                    .monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                    .help("Receiver capture and decoder sample rates")
            } else if receiving, let rate = external ? externalActivity?.sampleRate : snapshot.inputRate {
                Text(String(format: "%.3f MS/s", Double(rate) / 1_000_000))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .help("Receiver input sample rate")
            }
            Spacer(minLength: 0)
            if receiving && !external && snapshot.rfOverload {
                Label(receiver?.family == .sdrplay ? "Receiver overload" : "I/Q samples clipping",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize()
            }
            if receiving && external {
                if externalActivity?.rfOverload == true { Label("RF overload", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                if externalActivity?.iqClipping == true { Label("I/Q clipping", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
            let activityTitle = activity.map { scanPresentation($0.band).title }
            if let detail = external ? reservation?.name : activityTitle ?? issue ?? (receiving ? nil : snapshot.status) {
                Text(detail)
                    .foregroundStyle(activity == nil && issue != nil ? Color.orange : Color.secondary)
                    .lineLimit(1)
                    .help(detail)
            }
        }
        .font(.caption)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial)
    }

    @ViewBuilder private func receiverSelectionBar(activity: ReceiverBarActivity?) -> some View {
        if readOnlyRadioPanel != nil {
            HStack(spacing: 10) {
                receiverSelector
                Spacer()
                Text("Radio state, tuning, cable audio & APRS").font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 18).padding(.vertical, 10)
        } else {
            receiverPickerBar(activity: activity)
        }
    }

    private func receiverPickerBar(activity: ReceiverBarActivity?) -> some View {
        let phoneKey = usesKenwood ? "kenwood:\(kenwoodDeskActivity?.portID ?? kenwoodPortID)" : viewedReceiver.map { "sdr:\($0.physicalIdentity)" }
        let phoneLabel = phoneKey.flatMap { PhoneReceiverAudience.label(session.phoneReceiverAudiences[$0] ?? []) }
        let issue = inspectingSDR ? nil : inputError ?? session.receiverRequestError
        let external = usesKenwood ? nil : viewedExternal
        let detail: String
        if usesKenwood, bluetoothDeskSelected { detail = session.kenwoodBluetoothAPRS.link.status }
        else if usesKenwood { detail = kenwoodDeskActivity.map { "\($0.title) · \($0.status)" } ?? kenwood.status }
        else if let external { detail = "\(external.name) · \(external.activity?.detail ?? "Opening receiver…")" }
        else if let activity {
            let (title, status, _) = scanPresentation(activity.band)
            let receiverName = activity.receiver.map { " · \($0.name)" } ?? ""
            detail = "\(title)\(receiverName) · \(status)"
        } else {
            detail = issue ?? viewedSnapshot.status
        }
        let receiving = usesKenwood ? (bluetoothDeskSelected ? session.kenwoodBluetoothActivity?.connected == true : (kenwoodDeskActivity?.connected ?? kenwood.receiving))
            : external != nil ? external?.activity?.state.isReceiving == true : activity?.receiving ?? viewedSnapshot.receiving
        let receptionStatus: String
        if usesKenwood {
            receptionStatus = bluetoothDeskSelected ? session.kenwoodBluetoothActivity?.phase ?? "Stopped" : kenwoodDeskActivity?.phase ?? kenwood.receptionPhase
        } else if let external {
            receptionStatus = external.activity?.state.label ?? "In use"
        } else if activity?.band == .ftDigital {
            receptionStatus = session.ftReceptionPhase.label
        } else if let activity {
            receptionStatus = activity.receiving ? (activity.band.supportsIndependentReception ? "Receiving" : "Scanning") : "Starting"
        } else if viewedSnapshot.streamFailure != nil {
            receptionStatus = "Stopped · Error"
        } else {
            receptionStatus = !inspectingSDR && session.listeningBusy ? "Scanning" : viewedSnapshot.running ? (viewedSnapshot.receiving ? "Receiving" : "Starting") : "Stopped"
        }

        return HStack(spacing: 10) {
            receiverSelector
            Spacer()
            if let phoneLabel {
                Label(phoneLabel, systemImage: "iphone")
                    .foregroundStyle(.cyan).lineLimit(1).help(phoneLabel)
            }
            Text(detail)
                .foregroundStyle((usesKenwood ? kenwoodDeskActivity == nil && kenwood.problem : activity == nil && issue != nil) ? Color.orange : Color.secondary)
                .lineLimit(1)
                .help(detail)
            if usesKenwood {
                if let frequency = kenwoodDeskActivity == nil ? kenwood.receiverState?.frequency : kenwoodDeskActivity?.audioActivity?.frequency {
                    Text("\(frequencyText(frequency)) MHz").monospacedDigit().fixedSize()
                }
                if let packets = kenwoodDeskActivity?.packetActivity {
                    Text("\(packets.packetCount) packets").monospacedDigit().fixedSize()
                }
            } else if let external {
                if let frequencies = external.activity?.frequencies, frequencies.count == 1, let frequency = frequencies.first {
                    Text("\(frequencyText(frequency)) MHz").monospacedDigit().fixedSize()
                } else if external.activity == nil, let frequency = external.frequency {
                    Text("\(frequencyText(frequency)) MHz").monospacedDigit().fixedSize()
                }
            } else if let activity, activity.receiving {
                Text("\(frequencyText(activity.snapshot.tunedFrequency)) MHz")
                    .monospacedDigit()
                    .fixedSize()
            } else if viewedSnapshot.running, viewedSnapshot.tunedFrequency > 0 {
                Text("\(frequencyText(viewedSnapshot.tunedFrequency)) MHz").monospacedDigit().fixedSize()
            }
            Circle().fill(receiving ? .green : .gray).frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(receptionStatus)
        }
        .font(.caption)
        // Frequency and permission/status changes must not make this header
        // compete with the receiver plots for the window's remaining height.
        .frame(height: usesKenwood ? 68 : 24)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial)
    }

    private func frequencyText(_ value: UInt32) -> String {
        // Keep channel steps finer than 1 kHz intact when tuning from another window.
        let precision = value.isMultiple(of: 1_000) ? 3 : 6
        let formatted = String(format: "%.*f", precision, Double(value) / 1_000_000)
        return precision == 3 ? formatted : formatted.replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
    }

    private func tunePreset(_ value: UInt32, mode presetMode: ReceiverMode) {
        if usesKenwood {
            guard canTunePreset(value, mode: presetMode), let selected = KenwoodReceiveMode.matching(presetMode, frequency: value) else { return }
            if kenwood.listening {
                kenwood.tune(frequency: KenwoodSetupDraft.mhz(value), mode: selected)
            } else {
                Task {
                    await kenwood.start(portID: kenwoodPortID, audioID: kenwoodAudioID,
                                        initialFrequency: value, initialMode: selected, listeningBand: KenwoodBand(rawValue: kenwoodListeningBandRaw) ?? .b)
                }
            }
            return
        }
        guard !inspectingSDR, !session.listeningBusy else { return }
        radio.selectHDProgram(0)
        session.listen(value, mode: presetMode)
    }

    private func canTunePreset(_ value: UInt32, mode: ReceiverMode) -> Bool {
        if usesKenwood {
            guard !bluetoothDeskSelected else { return false }
            let band = kenwood.busy ? kenwood.listeningBand : KenwoodBand(rawValue: kenwoodListeningBandRaw) ?? .b
            guard let receiveMode = KenwoodReceiveMode.matching(mode, frequency: value),
                  (try? band.validateListening(value, mode: receiveMode)) != nil,
                  kenwoodDeskActivity == nil, !kenwoodUse.isShuttingDown else { return false }
            if kenwood.busy { return kenwood.listening }
            return !kenwoodPortID.isEmpty && !kenwoodAudioID.isEmpty && kenwoodUse.startBlocker(for: kenwoodPortID) == nil
        }
        return !inspectingSDR && !session.listeningBusy && !state.devices.isEmpty
    }

    private func presetIsSelected(_ value: UInt32, mode: ReceiverMode) -> Bool {
        if usesKenwood {
            if let activity = kenwoodDeskActivity {
                return activity.audioActivity?.frequency == value && activity.audioActivity?.modulation == KenwoodReceiveMode.matching(mode, frequency: value)
            }
            return kenwood.receiverState?.frequency == value &&
                KenwoodReceiveMode.matching(mode, frequency: value)?.rawValue == kenwood.receiverState?.mode
        }
        return self.mode == mode && hz == value
    }

    private var kenwoodStatusBar: some View {
        let activity = kenwoodDeskActivity
        let receiving = activity?.connected ?? kenwood.receiving
        let detail = activity?.status ?? kenwood.status
        return HStack(spacing: 12) {
            Label("Kenwood TH-D74", systemImage: activity?.usesBluetooth == true ? "antenna.radiowaves.left.and.right" : "cable.connector")
            Label(activity?.phase ?? kenwood.receptionPhase, systemImage: "circle.fill")
                .foregroundStyle(receiving ? Color.green : Color.secondary).fixedSize()
            if let frequency = activity == nil ? kenwood.receiverState?.frequency : activity?.audioActivity?.frequency {
                Text("\(frequencyText(frequency)) MHz").monospacedDigit().fixedSize()
            }
            if let packets = activity?.packetActivity {
                if let connection = packets.packetConnection { Text(connection.band.label).fixedSize() }
                Text("\(packets.packetCount) packets").monospacedDigit().foregroundStyle(.secondary)
            } else if receiving, activity == nil || activity?.audioActivity != nil {
                Text("48 kHz mono").monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Text(detail).foregroundStyle(activity == nil && kenwood.problem ? Color.orange : Color.secondary).lineLimit(1).help(detail)
        }
        .font(.caption).padding(.horizontal, 14).padding(.vertical, 8).background(.regularMaterial)
    }

    private func beginExploring() {
        guard explorer == nil, !session.listeningBusy, !hunt.overnight.running, !state.replaying,
              !inspectingSDR, session.listeningReceiver.map(session.phoneOwns) != true else { return }
        explorer = DeskExplorer(radio, device: session.selectedDevice)
        spectrumDisplay = .live
        liveBandExpanded = true
        waterfallZoom = 1
        frozenWaterfall = nil
        waterfallPin = nil
        rows.removeAll()
        if mode == .hdRadio { chooseExploreAudio(.wideFM) }
    }

    private func endExploring() {
        guard let explorer else { return }
        explorer.stop()
        self.explorer = nil
        frozenWaterfall = nil
        waterfallZoom = 1
        rows.removeAll()
    }

    private func listeningMode(at value: UInt32) -> ReceiverMode {
        explorer == nil ? mode : ExploreAudio(mode).decoder(at: value)
    }

    private func chooseExploreAudio(_ choice: ExploreAudio) {
        guard let explorer, !session.listeningBusy, !state.replaying, !hunt.overnight.running,
              explorer.engine == ObjectIdentifier(radio as AnyObject), explorer.device == session.selectedDevice,
              session.listeningReceiver.map(session.phoneOwns) != true else { return }
        let dial = radio.settings().frequency
        let decoder = choice.decoder(at: dial)
        if let issue = session.receptionIssue(dial, mode: decoder) { inputError = issue; return }
        mode = decoder
        radio.setMode(decoder)
        hdProgram = 0
        radio.selectHDProgram(0)
        session.clearReceiverRequestError()
        inputError = nil
    }

    private func tune() {
        guard !inspectingSDR, !session.listeningBusy else { return }
        guard let hz else { showFrequencyError(); return }
        let mode = listeningMode(at: hz)
        if let issue = session.receptionIssue(hz, mode: mode) { inputError = issue; return }
        inputError = nil
        session.clearReceiverRequestError()
        hdProgram = 0
        radio.selectHDProgram(0)
        radio.tune(hz, mode: mode)
    }

    private func stepFrequency(direction: Int) {
        guard let hz else { showFrequencyError(); return }
        let stepped = Int(hz) + direction * session.deskStep(for: mode)
        guard let next = UInt32(exactly: stepped), tuningRange.contains(next) else { showFrequencyError(); return }
        if let issue = session.receptionIssue(next, mode: listeningMode(at: next)) { inputError = issue; return }
        frequency = frequencyText(next)
        tune()
    }

    private func showFrequencyError() {
        let lower = Double(tuningRange.lowerBound) / 1_000_000
        let upper = Double(tuningRange.upperBound) / 1_000_000
        inputError = "Enter a frequency from \(lower.formatted()) to \(upper.formatted()) MHz for this receiver."
    }
}

struct DeskReceptionProfiles: View {
    @Environment(\.receiverDeskLayout) private var layout
    let session: RadioSession
    let device: RadioDevice
    @ObservedObject private var hunt: SignalHunt
    @ObservedObject private var monitor: OvernightMonitor
    @State private var managing = false
    @State private var issue: String?

    init(session: RadioSession, device: RadioDevice, fleet: DiscoveryFleet) {
        self.session = session
        self.device = device
        let hunt = fleet.hunt(for: device)
        self.hunt = hunt
        self.monitor = hunt.overnight
    }

    private var lockReason: String? {
        if monitor.running { return "Finish the timed session to switch profiles." }
        if hunt.recording != nil { return "Finish the recording to switch profiles." }
        return nil
    }

    var body: some View {
        let current = hunt.options.setup
        Menu {
            Picker("Antenna and location", selection: Binding(get: { hunt.options.setup }, set: select)) {
                ForEach(hunt.options.saved, id: \.self) { setup in
                    Text(setup.label).tag(setup)
                }
            }.pickerStyle(.inline).disabled(hunt.setupLocked)
            if let lockReason { Text(lockReason) }
            Divider()
            Button("Manage Profiles…", systemImage: "slider.horizontal.3") { managing = true }
        } label: {
            Label {
                Text(current == DiscoverySetup() ? current.antenna : current.label)
                    .lineLimit(1).truncationMode(.middle)
            } icon: {
                if hunt.setupLocked { Image(systemName: "lock.fill") }
                else { Image("YagiIcon").resizable().scaledToFit().frame(width: 16, height: 16) }
            }
        }
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        .frame(minWidth: 120, maxWidth: layout == .studio ? 200 : 230, alignment: .leading)
        .accessibilityIdentifier("desk-reception-profile")
        .accessibilityLabel("Antenna and location for \(device.name)")
        .accessibilityValue(current.label)
        .help("Antenna and location for \(device.name) · \(current.label)\n" +
              (lockReason ?? "Switching profiles clears the Signal Discovery Live list. Tuning and pins stay the same."))
        .sheet(isPresented: $managing) {
            DeskReceptionProfileSheet(session: session, hunt: hunt)
        }
        .alert("Couldn’t switch profiles", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }

    private func select(_ setup: DiscoverySetup) {
        guard setup != hunt.options.setup else { return }
        // A monitor can start or a profile can disappear while the menu is open.
        if let lockReason { issue = lockReason; return }
        guard session.receiverDevices.contains(where: { $0.physicalIdentity == device.physicalIdentity }) else {
            issue = "This receiver is no longer connected."
            return
        }
        guard hunt.options.saved.contains(setup) else {
            issue = "This setup is no longer saved for this receiver."
            return
        }
        hunt.use(setup)
    }
}

struct DeskReceptionProfileSheet: View {
    @Environment(\.receiverDeskLayout) private var layout
    @Environment(\.dismiss) private var dismiss
    let session: RadioSession
    let hunt: SignalHunt

    var body: some View {
        let studio = layout == .studio
        let receiver = hunt.device?.discoveryLabel ?? "SDR"
        VStack(alignment: .leading, spacing: 14) {
            if studio {
                StudioToolHeading(title: "Reception profiles", symbol: "antenna.radiowaves.left.and.right", subtitle: receiver)
            } else {
                HStack {
                    Text("Reception profiles").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text(receiver).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            ReceptionProfiles(session: session, hunt: hunt, monitor: hunt.overnight, showsHeading: false)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 760, height: 500)
        .studioDetailCanvas(studio)
    }
}

/// Resolve the preview and the click against the same receiver channel plan.
private struct WideCaptureHover: ViewModifier {
    let viewport: WaterfallViewport
    let size: CGSize
    let rows: [[Float]]
    let reference: RadioSnapshot
    let step: Int
    @State private var pointer: CGPoint?

    func body(content: Content) -> some View {
        if !rows.isEmpty {
            content
                .onContinuousHover { phase in
                    if case let .active(location) = phase { pointer = location }
                    else { pointer = nil }
                }
                .overlay {
                    if let pointer, size.width > 0, size.height > 0,
                       let row = Int(exactly: floor(pointer.y * 100 / size.height)), rows.indices.contains(row),
                       let channel = viewport.station(at: pointer.x / size.width, bins: rows[row],
                           mode: reference.mode, tuned: reference.tunedFrequency, step: step, wide: true) {
                        let x = viewport.position(of: Double(channel)) * size.width
                        ZStack {
                            Rectangle().fill(.white.opacity(0.7)).frame(width: 1)
                                .position(x: x, y: size.height / 2)
                            Text(String(format: "%.*f MHz", channel.isMultiple(of: 100_000) ? 1 : 4, Double(channel) / 1e6))
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 4))
                                .position(x: min(size.width - 52, max(52, x)),
                                          y: pointer.y < 26 ? size.height - 14 : 14)
                        }
                        .clipped().allowsHitTesting(false)
                    }
                }
        } else {
            content
        }
    }
}

private struct WideCaptureEdges: View {
    let viewport: WaterfallViewport

    var body: some View {
        Canvas { context, size in
            for edge in viewport.wideCaptureEdges {
                let left = edge.lowerBound * size.width, right = edge.upperBound * size.width
                let rect = CGRect(x: left, y: 0, width: right - left, height: size.height)
                context.fill(Path(rect), with: .color(.orange.opacity(0.11)))
                let inner = edge.upperBound < viewport.plot.upperBound ? right : left
                context.fill(Path(CGRect(x: inner, y: 0, width: 1, height: size.height)),
                             with: .color(.orange.opacity(0.6)))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// Pins give context beyond the receiver's live I/Q. No history is invented for
// those frequencies, and clicks in the margins never select an edge FFT bin.
private struct DeskBandGuide: View {
    let viewport: WaterfallViewport
    let pins: [PinnedStation]

    var body: some View {
        Canvas { context, size in
            let left = viewport.plot.lowerBound * size.width
            let right = viewport.plot.upperBound * size.width
            for x in [left, right] {
                context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(.cyan.opacity(0.8)))
            }
            let first = Int(ceil(viewport.visible.lowerBound / 1e6))
            let last = Int(floor(viewport.visible.upperBound / 1e6))
            for mhz in first..<max(first, last + 1) {
                let x = viewport.position(of: Double(mhz) * 1e6) * size.width
                if x < left || x > right {
                    context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(.white.opacity(0.12)))
                }
            }
            var labels: [CGRect] = []
            for pin in pins {
                let x = viewport.position(of: Double(pin.frequency)) * size.width
                guard x >= 0, x <= size.width, x < left || x > right else { continue }
                let marker = Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height))
                context.fill(marker, with: .color(.mint.opacity(0.45)))
                let low = x < left ? 0 : right
                let high = x < left ? left : size.width
                let name = context.resolve(Text(pin.name).font(.caption.weight(.medium)).foregroundColor(.mint))
                let nameWidth = name.measure(in: CGSize(width: 140, height: 16)).width
                let width = min(max(nameWidth + 16, 76), high - low - 10)
                guard width > 45 else { continue }
                let origin = max(low + 5, min(high - width - 5, x - width / 2))
                let slots = size.height > 115 ? [0, -37, 37] : [0]
                let options = slots.map { CGRect(x: origin, y: size.height / 2 - 16 + CGFloat($0), width: width, height: 32) }
                guard let rect = options.first(where: { candidate in !labels.contains { $0.intersects(candidate) } }) else { continue }
                labels.append(rect.insetBy(dx: -3, dy: -1))
                context.fill(Path(roundedRect: rect, cornerRadius: 5), with: .color(.black.opacity(0.75)))
                let textWidth = min(width - 6, nameWidth)
                context.draw(name, in: CGRect(x: rect.midX - textWidth / 2, y: rect.minY + 2, width: textWidth, height: 14))
                context.draw(Text(pin.frequencyMHz).font(.caption2).foregroundColor(.white),
                             at: CGPoint(x: rect.midX, y: rect.midY + 7))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct SpectrumView: View {
    @Environment(\.receiverDeskLayout) private var layout
    let bins: [Float]
    var tuningPosition: Double? = nil
    var passband: ClosedRange<Double>? = nil
    var levels = SpectrumLevelRange.standard
    var viewport: WaterfallViewport? = nil
    var sweep: FullFMSpectrum? = nil
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(layout == .studio ? StudioDeskColors.scope : Color(white: 0.055)))
            if let passband {
                let x = passband.lowerBound * size.width
                let width = max(1, (passband.upperBound - passband.lowerBound) * size.width)
                let filter = Path(CGRect(x: x, y: 0, width: width, height: size.height))
                context.fill(filter, with: .color(.cyan.opacity(0.12)))
                context.stroke(filter, with: .color(.cyan.opacity(0.55)), lineWidth: 1)
            }
            let span = levels.upperBound - levels.lowerBound
            func yPosition(_ db: Float) -> CGFloat {
                CGFloat(min(1, max(0, (levels.upperBound - db) / span))) * size.height
            }
            let step = layout == .studio && size.height < 55 ? 40 : (span > 50 || size.height < 75 ? 20 : 10)
            let firstTick = Int((levels.lowerBound / Float(step)).rounded(.up)) * step
            for db in stride(from: firstTick, through: Int(levels.upperBound), by: step) {
                let y = yPosition(Float(db))
                var line = Path(); line.move(to: CGPoint(x: 0, y: y)); line.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(line, with: .color(.white.opacity(0.12)), lineWidth: 1)
                if layout == .studio && y + 13 > size.height { continue }
                context.draw(Text("\(db)").font(.caption2).foregroundColor(.gray),
                             at: CGPoint(x: 18, y: min(y + 8, size.height - 8)))
            }
            if let tuningPosition {
                let x = CGFloat(tuningPosition) * size.width
                var marker = Path()
                marker.move(to: CGPoint(x: x, y: 0))
                marker.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(marker, with: .color(.white.opacity(0.5)),
                               style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            if let viewport, let sweep {
                var trace = Path()
                var move = true
                for (index, value) in sweep.bins.enumerated() {
                    let frequency = Double(FullFMSpectrum.lowerHz) + Double(index * Int(FullFMSpectrum.binWidth))
                    guard viewport.visible.contains(frequency), !viewport.capture.contains(frequency) else {
                        move = true
                        continue
                    }
                    let point = CGPoint(x: viewport.position(of: frequency) * size.width, y: yPosition(value))
                    if move { trace.move(to: point) } else { trace.addLine(to: point) }
                    move = false
                }
                context.stroke(trace, with: .color(.gray), lineWidth: 1)
            }
            guard bins.count > 1 else { return }
            let crop = viewport?.normalized ?? 0...1
            let plot = viewport?.plot ?? 0...1
            let width = (plot.upperBound - plot.lowerBound) * size.width
            let left = plot.lowerBound * size.width
            let lower = crop.lowerBound * Double(bins.count)
            let upper = crop.upperBound * Double(bins.count)
            context.clip(to: Path(CGRect(x: left, y: 0, width: width, height: size.height)))
            var path = Path()
            for i in Int(lower)...Int(ceil(upper)) {
                let point = CGPoint(x: left + width * (Double(i) - lower) / (upper - lower),
                                    y: yPosition(bins[min(i, bins.count - 1)]))
                if i == Int(lower) { path.move(to: point) } else { path.addLine(to: point) }
            }
            if layout == .studio {
                var area = path
                area.addLine(to: CGPoint(x: left + width, y: size.height))
                area.addLine(to: CGPoint(x: left, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .linearGradient(Gradient(colors: [.cyan.opacity(0.34), .blue.opacity(0.05)]),
                                                        startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            }
            context.stroke(path, with: .color(.cyan), lineWidth: 1.5)
        }.clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
struct WaterfallView: View {
    @Environment(\.receiverDeskLayout) private var layout
    let rows: [[Float]]
    var historyDepth = 100
    var horizontalRange: ClosedRange<Double> = 0...1
    var plot: ClosedRange<Double> = 0...1
    var maximumColumns = 256
    @State private var imageCache = WaterfallImageCache()
    var body: some View {
        let image = imageCache.image(rows: rows, historyDepth: historyDepth, horizontalRange: horizontalRange,
                                     maximumColumns: maximumColumns)
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(layout == .studio ? StudioDeskColors.scope : Color(white: 0.035)))
            if let image {
                let rect = CGRect(x: plot.lowerBound * size.width, y: 0,
                                  width: (plot.upperBound - plot.lowerBound) * size.width, height: size.height)
                context.draw(Image(decorative: image, scale: 1).interpolation(.none), in: rect)
            }
        }.clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct StationPinButton: View {
    @ObservedObject var session: RadioSession
    let station: PinnedStation
    var showLabel = false

    var body: some View {
        let pinned = session.isPinned(station)
        let action = pinned ? "Remove Pin" : "Add to Pinned"
        Button {
            session.togglePin(station)
        } label: {
            Label(action, systemImage: pinned ? "pin.fill" : "pin")
                .labelStyle(PinLabelStyle(showTitle: showLabel))
                .foregroundStyle(pinned ? Color.cyan : Color.secondary)
        }
        .buttonStyle(.borderless)
        .help("\(action) · \(station.name) · \(station.frequencyLabel)")
        .accessibilityLabel("\(action), \(station.name), \(station.frequencyLabel)")
    }
}

private struct PinLabelStyle: LabelStyle {
    let showTitle: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            if showTitle { configuration.title }
        }
    }
}

@MainActor
func stationPinMenu(session: RadioSession, station: PinnedStation) -> some View {
    let pinned = session.isPinned(station)
    return Button(pinned ? "Remove Pin" : "Add to Pinned", systemImage: pinned ? "pin.slash" : "pin") {
        session.togglePin(station)
    }
}

private struct PinnedStationEditor: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    let session: RadioSession
    let station: PinnedStation
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var frequency: String
    @State private var mode: ReceiverMode
    @State private var error: String?
    @State private var confirmingRemoval = false
    @FocusState private var editingName: Bool

    init(session: RadioSession, station: PinnedStation) {
        self.session = session
        self.station = station
        _name = State(initialValue: station.name)
        _frequency = State(initialValue: station.frequencyMHz)
        _mode = State(initialValue: station.mode)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if studio {
                StudioToolHeading(title: "Edit Pinned Station", symbol: "pin",
                                  subtitle: session.activeProfile?.name ?? station.frequencyLabel)
            } else { Text("Edit Pinned Station").font(.title2.bold()) }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Name")
                    TextField("Name", text: $name).labelsHidden().focused($editingName)
                }
                GridRow {
                    Text("Frequency (MHz)")
                    TextField("Frequency in MHz", text: $frequency).labelsHidden()
                }
                GridRow {
                    Text("Mode")
                    Picker("Mode", selection: $mode) {
                        ForEach(ReceiverMode.allCases.filter { $0 != .adsb && $0 != .ais }) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                }
            }
            .textFieldStyle(.roundedBorder)
            .studioToolPanel(studio, padding: 12)
            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            }
            HStack {
                Button("Remove Pin", role: .destructive) { confirmingRemoval = true }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: studio ? 456 : 430)
        .studioDetailCanvas(studio)
        .onAppear { editingName = true }
        .alert("Remove this pinned station?", isPresented: $confirmingRemoval) {
            Button("Remove Pin", role: .destructive, action: remove)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(station.name)
        }
    }

    private func remove() {
        do {
            try session.removePin(station.id)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() {
        do {
            try session.editPin(station.id, name: name, frequencyMHz: frequency, mode: mode)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Studio receiver activity

private extension ReceiverView {
    var studioSelection: String {
        if usesKenwood { return "kenwood" }
        if readOnlyRadioPanel != nil { return "ferrite:" + studioRadtelID }
        return "sdr:\(viewedReceiverID)"
    }

    private func radioTile(_ banner: ActivityBanner) -> StudioRadioTile {
        func sdr(_ device: RadioDevice?) -> String? { device.map { "sdr:\($0.id)" } }
        func handheld(_ radio: UUID) -> String {
            ferrite.radios.first(where: { $0.id == radio })?.name ?? "Radtel"
        }
        switch banner {
        case .sdr(let band):
            let device = session.assignedReceiver(for: band)
            let scan = scanPresentation(band)
            return StudioRadioTile(device?.name ?? scan.title, scan.title, "waveform.path.ecg", sdr(device))
        case .external(let name):
            let device = session.externalReceiver(for: name)
            return StudioRadioTile(device?.name ?? "SDR", name, "antenna.radiowaves.left.and.right", sdr(device))
        case .desk(let row):
            let status = row.failed ? "Stopped" : row.muted ? "Muted" : "Mac audio"
            return StudioRadioTile(row.device.name, "\(status) · \(frequencyText(row.frequency)) MHz",
                                   row.muted ? "speaker.slash" : "speaker.wave.2", sdr(row.device), active: row.receiving)
        case .phone(let row):
            return StudioRadioTile(row.device.name, "iPhone · \(frequencyText(row.frequency)) MHz",
                                   "iphone", sdr(row.device), active: row.receiving)
        case .aprs(let row):
            return StudioRadioTile(row.receiverName, "APRS · \(row.packetCount) packets", "location",
                                   row.kenwoodPortID != nil ? "kenwood" : nil, active: row.isConnected)
        case .kenwoodBluetooth(let row):
            return StudioRadioTile("TH-D74", "Bluetooth · \(row.packets) packets", "location", "kenwood", active: row.connected)
        case .kenwood(let row):
            return StudioRadioTile("TH-D74", row.title, "radio", "kenwood", active: row.receiving)
        case .deskKenwood:
            return StudioRadioTile("TH-D74", "Mac audio · \(kenwood.listeningBand.label)", "speaker.wave.2", "kenwood",
                                   active: kenwood.receiving)
        case .phoneKenwood(let use):
            return StudioRadioTile("TH-D74", "iPhone · \(use.phase.rawValue)", "iphone", "kenwood")
        case .kenwoodData(let use):
            return StudioRadioTile("TH-D74", "Data · \(use.phase.rawValue)", "text.bubble", "kenwood")
        case .kenwoodGPS(let use):
            return StudioRadioTile("TH-D74", "GPS · \(use.phase.rawValue)", "location", "kenwood")
        case .radtel(let receiver):
            return StudioRadioTile(handheld(receiver.radioID), "APRS · \(receiver.status)", "location",
                                   "ferrite:\(receiver.radioID.uuidString)")
        case .radtelAudio(let audio):
            return StudioRadioTile(handheld(audio.radioID), audio.recording ? "Recording" : "USB cable audio",
                                   audio.recording ? "record.circle" : "speaker.wave.2",
                                   "ferrite:\(audio.radioID.uuidString)", active: audio.active)
        case .radtelGPS(_, let gps):
            return StudioRadioTile("Radtel", gps.phase.rawValue, "location", nil)
        }
    }

    var studioActivityStrip: some View {
        let banners = activityBanners
        return HStack(spacing: 10) {
            // The receiver picker and its USB power badge must both fit before the divider.
            receiverSelector
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
            if profileReceiver != nil { Divider().padding(.vertical, 7) }
            receptionProfile
            Divider().padding(.vertical, 7)
            if studioActivityVisible {
                if banners.isEmpty {
                    Text("No active receiver sessions").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                } else {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(banners) { banner in
                                let tile = radioTile(banner)
                                StudioActivityButton(tile: tile, selected: tile.receiver == studioSelection) {
                                    if let receiver = tile.receiver, let selectStudioReceiver {
                                        selectStudioReceiver(receiver)
                                    } else { studioActivityID = banner.id }
                                } details: { studioActivityID = banner.id }
                            }
                        }.padding(.vertical, 4)
                    }
                    .scrollIndicators(.automatic)
                }
                StudioIconButton("Collapse receiver activity", "chevron.down") { studioActivityVisible = false }
            } else {
                Button("Receiver activity (\(banners.count))", systemImage: "chevron.up") {
                    studioActivityVisible = true
                }.buttonStyle(.plain)
                Spacer()
            }
            if !banners.isEmpty {
                Menu {
                    ForEach(banners) { banner in
                        let tile = radioTile(banner)
                        Button("\(tile.title) · \(tile.detail)") { studioActivityID = banner.id }
                    }
                } label: {
                    Label("All receiver activity", systemImage: "list.bullet").labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton).fixedSize().help("All active receivers and actions")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: studioActivityVisible ? StudioMetrics.stripHeight : 36)
        .background(StudioDeskColors.surface)
        .popover(isPresented: Binding(get: { studioActivityID != nil }, set: { if !$0 { studioActivityID = nil } }),
                 arrowEdge: .top) {
            if let current = banners.first(where: { $0.id == studioActivityID }) {
                let tile = radioTile(current)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        StudioSectionHeader(title: tile.title, symbol: tile.symbol)
                        Spacer()
                        if let receiver = tile.receiver, let selectStudioReceiver {
                            Button("View receiver") { studioActivityID = nil; selectStudioReceiver(receiver) }
                        }
                        StudioIconButton("Close activity", "xmark") { studioActivityID = nil }
                    }
                    activityDetail(current)
                }.padding(14).frame(width: 780).background(StudioDeskColors.workArea)
            } else {
                Text("This activity has ended.").padding().background(StudioDeskColors.workArea)
            }
        }
    }
}

// MARK: - Studio workspace and tuning

private extension ReceiverView {
    var studioHeader: some View {
        HStack(spacing: 9) {
            StudioIconButton(studioSidebarVisible ? "Hide apps" : "Show apps", "sidebar.left") {
                studioSidebarVisible.toggle()
            }
            if !studioSidebarVisible {
                StudioIconButton("Search apps", "magnifyingglass") {
                    studioSidebarVisible = true
                    DispatchQueue.main.async { NotificationCenter.default.post(name: .studioFocusAppSearch, object: nil) }
                }.keyboardShortcut("k", modifiers: .command)
            }
            if usesKenwood || readOnlyRadioPanel != nil {
                StudioSectionHeader(title: usesKenwood ? "Kenwood TH-D74" : "Radtel · Ferrite", symbol: "radio")
            } else {
                Text(viewedReceiver?.name ?? "Receiver Desk").font(.headline).lineLimit(1)
                if inspectingSDR {
                    StudioStatus(label: "Inspecting", color: .orange)
                } else {
                    let label = state.replaying ? "Replay" : state.receiving ? "Live" : state.running ? "Starting" : "Idle"
                    StudioStatus(label: label, color: state.replaying ? .orange : state.receiving ? .green : .secondary)
                        .fixedSize()
                }
            }
            Spacer(minLength: 4)
            LocationProfileControls(session: session, compact: true).frame(maxWidth: 140)
            Divider().frame(height: 18)
            StudioIconButton("iPhone Remote", "iphone", active: !session.phoneReceiverActivities.isEmpty) {
                openWindow(id: "iphone-remote")
            }
            if readOnlyRadioPanel == nil && !usesKenwood && !inspectingSDR {
                StudioIconButton("Receiver details", "info.circle", active: showingDetails) { showingDetails.toggle() }
                    .popover(isPresented: $showingDetails) { receiverDetails }
                StudioIconButton(studioControlsVisible && !studioMaximized ? "Hide inspector" : "Show signal controls", "sidebar.right",
                                 active: studioControlsVisible && !studioMaximized) {
                    if studioMaximized { studioMaximized = false; studioControlsVisible = true }
                    else { studioControlsVisible.toggle() }
                    if studioControlsVisible { studioSignalID = false }
                }
                Button(action: toggleListening) {
                    Label(state.running ? "Stop" : "Start", systemImage: "power")
                        .font(.callout.weight(.semibold))
                }.buttonStyle(.borderedProminent)
                    .tint(state.running ? Color.red : StudioDeskColors.accent)
                    .disabled(session.listeningBusy || (!state.running && state.devices.isEmpty))
            }
        }
        .frame(height: 32)
    }

    func studioTunePin(_ pin: PinnedStation) {
        guard canTunePreset(pin.frequency, mode: pin.mode) else { return }
        if usesKenwood { tunePreset(pin.frequency, mode: pin.mode) }
        else { session.listen(pin.frequency, mode: pin.mode) }
    }

    var studioPins: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Button { studioPinsVisible.toggle() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "pin")
                        Text("Pinned Stations")
                        Image(systemName: studioPinsVisible ? "chevron.down" : "chevron.right").imageScale(.small)
                    }
                }
                .buttonStyle(.plain).accessibilityValue(studioPinsVisible ? "Expanded" : "Collapsed")
                Spacer()
                studioStationList(compact: false)
            }.font(.callout.weight(.medium))
            if let message = pinRemovalError ?? session.pinError {
                Text(message).foregroundStyle(.orange).font(.caption)
            }
            if studioPinsVisible {
                if session.pinnedStations.isEmpty {
                    Text("Pin a station from the tuner or a channel list.").foregroundStyle(.secondary).font(.callout)
                } else {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 8) {
                            ForEach(session.pinnedStations) { station in
                                StudioPinTile(station: station,
                                    selected: presetIsSelected(station.frequency, mode: station.mode),
                                    available: canTunePreset(station.frequency, mode: station.mode),
                                    tune: { studioTunePin(station) },
                                    edit: { pinToEdit = station },
                                    remove: { pinToRemove = station; confirmingPinRemoval = true })
                            }
                        }
                    }.frame(height: 48)
                }
            }
        }
    }

    func studioStationList(compact: Bool) -> some View {
        Button { studioAllPins = true } label: {
            if compact {
                Label("All pinned stations", systemImage: "list.bullet").labelStyle(.iconOnly)
                    .frame(width: 26, height: 28).contentShape(Rectangle())
            } else {
                Text("All stations (\(session.pinnedStations.count))")
            }
        }
        .foregroundStyle(StudioDeskColors.highlight).buttonStyle(.plain)
        .help("Tune, edit or remove a pinned station")
        .popover(isPresented: $studioAllPins) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    StudioSectionHeader(title: "Pinned Stations", symbol: "pin")
                    Spacer()
                    Text("\(session.pinnedStations.count)").monospacedDigit().foregroundStyle(StudioDeskColors.secondary)
                }
                if session.pinnedStations.isEmpty { Text("No pinned stations in this profile.").foregroundStyle(.secondary) }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(session.pinnedStations) { station in
                            HStack {
                                Text(station.name).lineLimit(1)
                                Spacer()
                                Text(station.frequencyLabel).monospacedDigit()
                                Button("Tune") { studioAllPins = false; studioTunePin(station) }
                                    .disabled(!canTunePreset(station.frequency, mode: station.mode))
                                Button("Edit") { studioAllPins = false; pinToEdit = station }
                                StudioIconButton("Remove \(station.name)", "trash") {
                                    studioAllPins = false; pinToRemove = station; confirmingPinRemoval = true
                                }
                            }
                        }
                    }
                }.frame(height: min(320, CGFloat(session.pinnedStations.count) * 38))
            }.padding(16).frame(width: 490).background(StudioDeskColors.workArea)
        }
    }

    func studioTuning(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if session.listeningBusy {
                            Text(foregroundActivityFrequency.map(frequencyText) ?? "—")
                                .accessibilityLabel("Listening frequency in MHz")
                        } else {
                            TextField("Frequency in MHz", text: $frequency)
                                .focused($frequencyFocused).labelsHidden()
                                .accessibilityLabel("Frequency in MHz").textFieldStyle(.plain)
                                .frame(width: frequency.count > 8 ? 230 : 183)
                                .onSubmit { tune() }
                                .help("Edit frequency, then press Return to tune.")
                                .overlay(alignment: .bottom) {
                                    if frequencyFocused { Rectangle().fill(StudioDeskColors.accent).frame(height: 1) }
                                }
                        }
                        Text("MHz").font(.headline).foregroundStyle(StudioDeskColors.secondary).fixedSize()
                        StudioIconButton("Tune", "arrow.turn.down.left", active: frequencyFocused) { tune() }
                    }
                    .font(.system(size: frequency.count > 8 ? 32 : 36, weight: .medium, design: .monospaced))
                    HStack(spacing: 4) {
                        modePicker.labelsHidden().frame(width: 144).controlSize(.small)
                        StudioIconButton("Tune down", "chevron.left") { stepFrequency(direction: -1) }
                        Picker("Tuning step", selection: Binding(get: { session.deskStep(for: mode) },
                            set: { session.setDeskStep($0, for: mode) })) {
                            ForEach(mode.deskSteps, id: \.self) { step in
                                Text(step < 1000 ? "\(step) Hz" : ReceiverDeskControlsView.kilohertz(step)).tag(step)
                            }
                        }.labelsHidden().controlSize(.small).fixedSize()
                        StudioIconButton("Tune up", "chevron.right") { stepFrequency(direction: 1) }
                    }
                }.fixedSize().disabled(session.listeningBusy)
                Spacer(minLength: 0)
                StudioStation(state: state, name: viewedReceiver?.name ?? "SDR", pins: session.pinnedStations,
                              idleDial: session.listeningBusy || state.running ? nil : tuningPin)
                    .frame(maxWidth: 285, alignment: .trailing)
                if compact { studioStationList(compact: true) }
                pinTuningButton.labelStyle(.iconOnly).buttonStyle(.borderless)
                    .disabled(session.listeningBusy)
            }
            if !session.listeningBusy && (explorer != nil || mode == .hdRadio) {
                stationDetails
            } else if state.running && mode == .broadcastFM {
                HStack(spacing: 10) {
                    Text(state.stereoLocked && !forceMono ? "Stereo" : "Mono")
                    Text(state.rds.receiving ? "RDS" : "Waiting for RDS")
                    if let pi = state.rds.pi { Text(String(format: "PI %04X", pi)).monospaced() }
                    Text(state.rds.text).lineLimit(1)
                }.font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var studioTransport: some View {
        let pins = session.pinnedStations
        let unavailable = pins.isEmpty || session.listeningBusy || state.devices.isEmpty
        return HStack(spacing: 7) {
            Button(state.replaying ? "Go Live" : "Replay", systemImage: state.replaying ? "forward.end" : "gobackward") {
                if state.replaying { radio.goLive() } else { radio.startReplay() }
            }.buttonStyle(.plain).font(.callout.weight(.medium))
                .disabled(session.listeningBusy || session.muted || !state.running || state.replaySeconds == 0)
            Text("\(state.replaySeconds)s").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            ProgressView(value: Double(min(60, max(0, state.replaySeconds))), total: 60)
                .progressViewStyle(.linear).frame(minWidth: 22)
                .accessibilityLabel("Replay history").accessibilityValue("\(state.replaySeconds) seconds")
                .help("Available replay history for this tuning")
            StudioIconButton("Previous pinned station", "backward.end.fill") { jumpPin(-1, pins) }
                .disabled(unavailable)
            StudioIconButton("Next pinned station", "forward.end.fill") { jumpPin(1, pins) }
                .disabled(unavailable)
            Divider().frame(height: 18)
            StudioIconButton(session.muted ? "Unmute" : "Mute", session.muted ? "speaker.slash.fill" : "speaker.wave.2",
                             active: session.muted) { session.muted.toggle() }
            Slider(value: $session.volume, in: 0...1) { Text("Volume") }.labelsHidden().frame(maxWidth: 105)
            Text("\(Int(session.volume * 100))%").monospacedDigit().font(.caption).frame(width: 35)
            playbackEqualizerButton
            StudioIconButton("Song Identification", "music.note") { openWindow(id: "song-identification") }
        }
        .padding(.horizontal, 6)
    }

    func jumpPin(_ direction: Int, _ pins: [PinnedStation]) {
        guard !pins.isEmpty else { return }
        let current = pins.firstIndex { presetIsSelected($0.frequency, mode: $0.mode) } ?? (direction > 0 ? -1 : 0)
        studioTunePin(pins[(current + direction + pins.count) % pins.count])
    }
}

// MARK: - Studio spectrum and inspector

private extension ReceiverView {
    var studioSDR: some View {
        GeometryReader { proxy in
            let shown = studioControlsVisible && !studioMaximized
            let below = studioDock.isBelow(width: proxy.size.width)
            let dockHeight = min(230, max(166, proxy.size.height * 0.29))
            let height = proxy.size.height - (shown && below ? dockHeight + 10 : 0)
            let arrangement = below ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 14))
            arrangement {
                studioStage(height: height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if shown {
                    studioInspector(below: below)
                        .frame(width: below ? nil : StudioMetrics.inspectorWidth, height: below ? dockHeight : nil)
                }
            }
        }
    }

    func studioStage(height: CGFloat) -> some View {
        // Keep the dial outside the scrolling plots. A restored scroll offset
        // could otherwise hide part of the frequency until the editor got focus.
        let compact = height < 480
        let minimumScopeHeight: CGFloat = spectrumDisplay == .fullFM ? 330 : 235
        return VStack(alignment: .leading, spacing: compact ? 5 : 10) {
            if !studioMaximized {
                studioTuning(compact: compact)
                    .fixedSize(horizontal: false, vertical: true)
                if !compact {
                    studioPins
                } else if let message = pinRemovalError ?? session.pinError {
                    Text(message).foregroundStyle(.orange).font(.caption)
                }
            }
            GeometryReader { space in
                if space.size.height < minimumScopeHeight {
                    ScrollView {
                        studioScope.frame(minHeight: minimumScopeHeight)
                    }
                } else {
                    studioScope
                }
            }
            if !studioMaximized { studioTransport }
        }
    }

    var canSwitchWideCapture: Bool {
        !session.listeningBusy && !inspectingSDR && !state.replaying && !hunt.overnight.running &&
        explorer == nil && session.listeningReceiver.map(session.phoneOwns) != true
    }

    var wideCaptureTitle: String {
        session.listeningReceiver?.family == .sdrplay ? "Wide Capture · 10 MHz" : "Wide Capture · 2.56 MHz"
    }

    func switchWideCapture() {
        guard canSwitchWideCapture else { return }
        frozenWaterfall = nil
        waterfallPin = nil
        liveBandExpanded = true
        waterfallZoom = 1
        session.setWideCaptureEnabled(!session.wideCaptureEnabled)
    }

    // The Desk publishes new frames while AppKit tracks the pointer. Keep
    // the menu and each open submenu alive across those unrelated updates.
    private struct StudioSpectrumMenu: NSViewRepresentable {
        struct Options: Equatable {
            let display: SpectrumDisplay
            let range: SpectrumLevelRange
            let smoothing: SpectrumSmoothing
            let expanded: Bool
            let receiver: String?
            let wideTitle: String
            let wide: Bool
            let canSwitch: Bool
        }

        enum Choice {
            case display(SpectrumDisplay), range(SpectrumLevelRange), smoothing(SpectrumSmoothing)
            case wide(String, Bool), expand(Bool)
        }

        let options: Options
        let choose: (Choice) -> Void

        @MainActor final class Coordinator: NSObject {
            var rendered: Options?
            var choose: ((Choice) -> Void)?

            @objc func selectItem(_ sender: NSMenuItem) {
                if let choice = sender.representedObject as? Choice { choose?(choice) }
            }

            @discardableResult
            func add(_ title: String, _ choice: Choice, to menu: NSMenu, checked: Bool = false) -> NSMenuItem {
                let item = menu.addItem(withTitle: title, action: #selector(selectItem(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = choice
                item.state = checked ? .on : .off
                return item
            }

            func picker<T: CaseIterable & RawRepresentable & Equatable>(_ title: String, in menu: NSMenu,
                    selected: T, choice: (T) -> Choice) where T.RawValue == String {
                let child = NSMenu(title: title)
                for value in T.allCases {
                    add(value.rawValue, choice(value), to: child, checked: value == selected)
                }
                menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = child
            }
        }

        func makeCoordinator() -> Coordinator { Coordinator() }

        func makeNSView(context: Context) -> NSPopUpButton {
            let button = NSPopUpButton(frame: .zero, pullsDown: true)
            button.identifier = NSUserInterfaceItemIdentifier("StudioSpectrumMenu")
            button.isBordered = false
            button.controlSize = .small
            button.font = .preferredFont(forTextStyle: .headline)
            return button
        }

        func updateNSView(_ button: NSPopUpButton, context: Context) {
            let coordinator = context.coordinator
            coordinator.choose = choose
            guard options != coordinator.rendered else { return }
            coordinator.rendered = options
            let title = options.display == .live ? "Spectrum" : "Full FM"
            let menu = NSMenu(title: title)
            menu.autoenablesItems = false
            // A pull-down button uses the first item as its closed title.
            menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            coordinator.picker("Display", in: menu, selected: options.display, choice: Choice.display)
            if options.display == .live {
                menu.addItem(.separator())
                if let receiver = options.receiver {
                    let item = coordinator.add(options.wideTitle, .wide(receiver, !options.wide), to: menu, checked: options.wide)
                    item.isEnabled = options.canSwitch
                    item.toolTip = "Use Automatic hardware bandwidth. Changing the capture restarts reception."
                    menu.addItem(.separator())
                }
                coordinator.picker("Level range", in: menu, selected: options.range, choice: Choice.range)
                coordinator.picker("Smoothing", in: menu, selected: options.smoothing, choice: Choice.smoothing)
                coordinator.add(options.expanded ? "Collapse band" : "Show band", .expand(!options.expanded), to: menu)
            }
            button.menu = menu
            button.setAccessibilityLabel(title)
            button.invalidateIntrinsicContentSize()
        }
    }

    private var studioSpectrumMenu: some View {
        let options = StudioSpectrumMenu.Options(display: spectrumDisplay, range: spectrumRange,
            smoothing: spectrumSmoothing, expanded: liveBandExpanded,
            receiver: mode.supportsWideCapture ? session.listeningReceiver?.physicalIdentity : nil,
            wideTitle: wideCaptureTitle, wide: session.wideCaptureEnabled, canSwitch: canSwitchWideCapture)
        return StudioSpectrumMenu(options: options) { choice in
            switch choice {
            case .display(let value): spectrumDisplay = value
            case .range(let value): spectrumRange = value
            case .smoothing(let value): spectrumSmoothing = value
            case .expand(let value): liveBandExpanded = value
            case .wide(let receiver, let enabled):
                guard session.listeningReceiver?.physicalIdentity == receiver, canSwitchWideCapture,
                      mode.supportsWideCapture, session.wideCaptureEnabled != enabled else { return }
                if state.running { confirmingWideCapture = true }
                else { switchWideCapture() }
            }
        }.fixedSize()
    }

    var studioScope: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                studioSpectrumMenu
                if spectrumDisplay == .live {
                    WaterfallDetectionControls(enabled: $hunt.enabled, sensitivity: $hunt.sensitivity,
                        detector: Binding(get: { detector }, set: { detector = $0; hunt.stream.detector = $0 }),
                        locked: hunt.overnight.running) { signal in
                            inspectDetection(signal, detector: detector, live: true)
                        }
                    if mode == .shortwaveAM {
                        StudioIconButton("Shortwave Guide", "book") { openWindow(id: "shortwave-guide") }
                    }
                    Spacer(minLength: 0)
                    peakReadout
                } else {
                    Button("Live band") { spectrumDisplay = .live }
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise", action: session.refreshFullFMSpectrum)
                        .disabled(session.scanning)
                }
                StudioIconButton(studioMaximized ? "Exit expanded view" : "Expand spectrum",
                                 studioMaximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                    studioMaximized.toggle()
                    liveBandExpanded = true
                }
            }
            .controlSize(.small)
            .alert(session.wideCaptureEnabled ? "Turn off Wide Capture?" : "Turn on \(wideCaptureTitle)?", isPresented: $confirmingWideCapture) {
                Button(session.wideCaptureEnabled ? "Turn Off" : "Turn On") { switchWideCapture() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Changing the capture restarts reception and clears replay history. If you are listening to HD Radio, it will need to lock again. Wide Capture requires Automatic hardware bandwidth.")
            }
            if spectrumDisplay == .fullFM { fullFMSpectrumPanel }
            else if liveBandExpanded {
                if let problem = state.wideCaptureError {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange).lineLimit(2).help(problem)
                }
                signalDisplays(compact: true)
                    .controlSize(.small)
            } else {
                Spacer()
                Button("Show spectrum and waterfall") { liveBandExpanded = true }
                    .frame(maxWidth: .infinity)
                Spacer()
            }
            HStack(spacing: 8) {
                Button("Signal ID", systemImage: "scope") { inspectStudioDial() }
                    .buttonStyle(.plain).foregroundStyle(StudioDeskColors.highlight)
                    .disabled(session.listeningBusy || (frozenWaterfall == nil && (!state.receiving || rows.isEmpty)))
                    .help("Inspect the tuned frequency or right-click any waterfall trace")
                Spacer(minLength: 0)
                SpectrumReadouts(frequencyLabel: nil, noiseFloor: state.running ? displayedTrace.noiseFloor : nil,
                                 rfOverload: state.running ? state.rfOverload : nil, cpuCores: cpuMeter.cores)
            }.font(.caption)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .studioPanel(padding: 10)
    }

    func inspectStudioDial() {
        let source = frozenWaterfall?.snapshot ?? state
        identifyWaterfall(at: Double(source.tunedFrequency))
    }

    func studioInspector(below: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if studioSignalID {
                    StudioIconButton("Back to Signal Controls", "chevron.left") { studioSignalID = false }
                }
                StudioSectionHeader(title: studioSignalID ? "Signal ID" : "Signal Controls",
                                    symbol: studioSignalID ? "scope" : "slider.horizontal.3")
                Spacer()
                StudioDockMenu(below: below)
                StudioIconButton("Close inspector", "xmark") {
                    studioControlsVisible = false
                    studioSignalID = false
                }
            }.padding(.horizontal, 12).padding(.vertical, 6)
            Divider()
            if studioSignalID {
                StudioSignalSummary(session: session, docked: below) { value, mode in
                    guard canTunePreset(value, mode: mode), session.receptionIssue(value, mode: mode) == nil else { return }
                    tunePreset(value, mode: mode)
                }
            } else {
                signalControls(docked: below)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .studioPanel(padding: 0)
    }
}
