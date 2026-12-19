import SwiftUI

/// Offline reference only. Opening this guide never connects, reads settings,
/// changes a radio, enables transmit or requests Bluetooth/location access.
struct RadioSetupGuideView: View {
    var body: some View {
        List {
            Section("Choose your radio") {
                NavigationLink { RadioSetupRadioView(radio: .kenwood) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Kenwood TH-D74")
                        Text("iPhone with B.B. Link · Mac direct Bluetooth").font(.caption).foregroundStyle(.secondary)
                    }
                }
                NavigationLink { RadioSetupRadioView(radio: .radtel) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Radtel RT-950 Pro · Ferrite")
                        Text("Direct Bluetooth Link and KISS APRS").font(.caption).foregroundStyle(.secondary)
                    }
                }
                NavigationLink { RadioSetupRadioView(radio: .rtlSDR) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("RTL-SDR")
                        Text("USB wideband receiver · Blog V4 reference").font(.caption).foregroundStyle(.secondary)
                    }
                }
                NavigationLink { RadioSetupRadioView(radio: .sdrplay) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("SDRplay")
                        Text("USB wideband receiver · RSP2pro reference").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Recommended starting settings") {
                guide("One owner per connection", "Stop the previous app or device before another one connects to that Bluetooth endpoint. Through Mac uses the Mac’s connection; the phone does not also connect to the radio.")
                guide("Receive first", "Begin with transmit and automatic ACKs off. Set the intended APRS frequency and matching modem speed on the handheld. Frequency choices depend on your local network; a Bluetooth connection does not verify RF settings.")
                guide("Use the exact station address", "Set the app’s callsign and SSID for this station. Give separate simultaneous stations distinct SSIDs, and address replies to the peer’s exact callsign/SSID. Start a nearby two-radio check with a blank path for direct RF.")
                guide("Keep tuning simple", "Use the handheld for frequency changes. Enable only the transmit feature you intend to use, and review each beacon or message before confirming.")
            }
            Section("Check the connection") {
                guide("Separate the two hops", "For B.B. Link, confirm both phone → adapter and adapter → Kenwood. For Through Mac, confirm phone → Mac and the Mac’s radio health separately.")
                guide("Look for valid packets", "Connection health calls reception recent for ten minutes. A quiet channel is unconfirmed, rather than automatically failed. Check the last packet’s actual age.")
                guide("Confirm outgoing messages", "Submitted to USB/Bluetooth means the app handed off data. A matching peer ACK or rejection identifies the remote response; it is stronger evidence than a connected icon.")
            }
            Section("Other receivers") {
                Text("RTL-SDR and SDRplay receivers connect to the Mac over USB. The iPhone controls those receivers through the Mac’s network connection; they have no radio Bluetooth menu to configure here.")
                Text("Use the gear → Connect to Mac… to pair with your Mac. Radio → Receiver selects a Mac receiver or Radtel · Direct Bluetooth; APRS has its own Through Mac, B.B. Link and Radtel choices.")
            }
            Section {
                Text("This is a reference guide. It does not apply settings or open connections. Menu labels can vary with radio and firmware; match the on-radio label before changing a value.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        #if os(iOS)
        .studioDetailPage("Radio Setup", symbol: "antenna.radiowaves.left.and.right",
                          subtitle: "Offline guides for handhelds and USB receivers")
        #else
        .navigationTitle("Radio Setup")
        #endif
    }
}

enum RadioSetupRadio: Hashable {
    case kenwood, radtel, rtlSDR, sdrplay
    var title: String {
        switch self {
        case .kenwood: "Kenwood TH-D74"
        case .radtel: "Radtel · Ferrite"
        case .rtlSDR: "RTL-SDR"
        case .sdrplay: "SDRplay · RSP2pro"
        }
    }
}

struct RadioSetupRadioView: View {
    let radio: RadioSetupRadio
    var body: some View {
        List {
            switch radio {
            case .kenwood: kenwood
            case .radtel: radtel
            case .rtlSDR: rtlSDR
            case .sdrplay: sdrplay
            }
            Section {
                ReceiverSupportView(radio: radio)
            }
        }
        #if os(iOS)
        .studioDetailPage(radio.title, symbol: "radio", subtitle: "Connections, recommended settings and support")
        #else
        .navigationTitle(radio.title)
        #endif
    }
    @ViewBuilder private var rtlSDR: some View {
        Section("What it is") {
            Text("An inexpensive USB software-defined receiver. It sends raw I/Q samples to the Mac, where Skywave turns them into audio, spectrum/waterfall displays and supported digital decodes. It receives only; it cannot transmit APRS messages or beacons.")
        }
        Section("Technical abilities · Blog V4 reference") {
            guide("Frequency coverage", "500 kHz–1.766 GHz, including HF through the V4’s built-in upconverter. Other RTL-SDR tuners and older dongles can have different coverage and HF requirements.")
            guide("Samples and bandwidth", "RTL2832U 8-bit ADC. The V4 datasheet specifies 2.56 MHz stable bandwidth; 3.2 MHz can drop samples. Skywave’s ordinary listening profile captures 2.048 million complex samples per second; fixed decoder profiles choose their own rates.")
            guide("What that means", "Useful for broadcast, airband, weather, marine and amateur reception with a suitable antenna. Strong nearby stations can overload the 8-bit receiver, so maximum gain is not always the best setting.")
        }
        Section("Controls available in Skywave") {
            Text("Automatic or manual tuner gain, supported tuner hardware bandwidth, software channel filtering and the available audio/noise-processing controls. Actual gain steps and hardware bandwidth support come from the detected tuner. Software filters and digital decoders run on the Mac.")
        }
        sdrConnection
        Section("Recommended starting settings") {
            Text("Use a suitable antenna, start with automatic tuner gain and automatic hardware bandwidth, then select the listening mode and channel width for the signal. If strong signals create false stations or distortion, reduce manual gain before adding software filtering.")
            Text("The Mac app includes its RTL-SDR driver libraries. Close other SDR software that owns the dongle before starting a Skywave session. Each active receiver/decoder keeps its own reservation.")
        }
        Section("Reference") {
            Link("RTL-SDR Blog V4 manufacturer datasheet", destination: URL(string: "https://www.rtl-sdr.com/wp-content/uploads/2024/12/RTLSDR_V4_Datasheet_V_1_0.pdf")!)
            Text("Specifications describe the Blog V4, not every RTL-compatible dongle. Reference checked December 2, 2026.").font(.footnote).foregroundStyle(.secondary)
        }
    }
    @ViewBuilder private var sdrplay: some View {
        Section("What it is") {
            Text("A USB software-defined receiver with selectable antenna inputs and a filtered RF front end. Skywave’s current integration targets the RSP2pro. It supplies I/Q to Mac audio, spectrum/waterfall and supported decoder features, and remains receive-only.")
        }
        Section("Technical abilities · RSP2pro reference") {
            guide("Frequency coverage", "1 kHz–2 GHz overall. The manufacturer specifies 1 kHz–30 MHz for High-Z and 1.5 MHz–2 GHz for the A/B coax inputs. Select the input appropriate for the frequency and antenna.")
            guide("ADC and capture", "12-bit native ADC, with a manufacturer sample-rate maximum of 10.66 million samples per second. SDRplay advertises up to 10 MHz spectrum visibility with suitable software; Skywave’s capture rate and displayed span depend on the active feature.")
            guide("Front end", "Automatic RF preselection, selectable hardware IF bandwidth and RF/IF gain controls help manage strong signals. RSP2pro offers Antenna A, Antenna B and High-Z inputs; those are selectable inputs on one receiver, rather than three independently tuned receivers.")
            Text("Other RSP models have different ADCs, inputs and operating modes. These RSP2pro specifications do not imply support for every SDRplay model or dual-tuner/diversity operation.").font(.footnote).foregroundStyle(.secondary)
        }
        Section("Controls available in Skywave") {
            Text("Frequency/input-aware LNA settings, automatic IF gain or manual IF gain reduction, A/B/High-Z selection, hardware IF bandwidth and the combined MW/FM broadcast notch on A/B. More IF gain reduction means less gain. RF preselection follows tuning automatically. Software channel filters and audio/noise processing are separate controls.")
            Text("Skywave currently offers automatic hardware bandwidth plus 200, 300, 600 and 1536 kHz choices where applicable. Decoder capture profiles retain their required settings. The broadcast notch is bypassed on High-Z and inside the protected broadcast ranges.")
        }
        sdrConnection
        Section("Recommended starting settings") {
            Text("Use A/B for VHF/UHF, and the appropriate HF input for your antenna. Begin with automatic IF gain and hardware bandwidth, watch the overload indicator, and reduce gain when strong signals distort reception. Increase gain only when it improves the wanted signal.")
            Text("The Mac needs the separately installed SDRplay Hardware API. Skywave’s current RSP2pro integration uses API 3.15; follow the API requirement for your Skywave release. Close competing SDR applications before starting. Multiple active Skywave features need separate available receivers.")
        }
        Section("References") {
            Link("SDRplay RSP2 / RSP2pro manufacturer datasheet", destination: URL(string: "https://www.sdrplay.com/wp-content/uploads/2016/12/161214RSP2and2ProDatasheet.pdf")!)
            Link("SDRplay macOS Hardware API", destination: URL(string: "https://sdrplay.com/download/hardware-api-macos/")!)
            Text("Model-specific hardware specifications and Skywave’s exposed controls are listed separately. References checked December 2, 2026.").font(.footnote).foregroundStyle(.secondary)
        }
    }
    @ViewBuilder private var sdrConnection: some View {
        Section("USB on Mac · network on iPhone") {
            Text("Connect the SDR to the Mac over USB and select it in Receiver Setup. On iPhone use the gear → Connect to Mac…, then Radio → Receiver. Live Audio and Spectrum use the Mac’s receiver session. No Bluetooth pairing, handheld menu numbers or direct iPhone USB SDR driver are involved.")
            Text("On the Mac, Receiver Setup lists compatible features for the selected SDR. Open a feature there to choose its settings and start reception. On iPhone, use the Radio, Spectrum, Digital and APRS interfaces through the Mac.")
        }
    }
    @ViewBuilder private var kenwood: some View {
        Section("Recommended packet profile") {
            Text("Use the data band you intend to dedicate to packets. Band B in VFO is a useful starting point for Skywave’s optional Packet Setup. Tune that band on the handheld, using the frequency and 1200/9600 speed required by the network. Ordinary reception does not require an app retune.")
            Text("For an ordinary 1200-bps APRS network, start with FM and KISS 12. Use KISS 96 only with a matching 9600-bps network. Keep transmit off in Skywave until reception works.")
        }
        Section("Menu quick reference") {
            menu("930", "Bluetooth", "On")
            menu("934", "Pairing Mode", "Use when pairing a new adapter or Mac")
            menu("983", "KISS", "Bluetooth for either Bluetooth connection")
            menu("505", "Data Speed", "1200 bps, or the network’s matching 9600 bps")
            menu("506", "Data Band", "Your chosen packet band; B is a useful starting point")
            menu("507", "DCD Sense", "Busy is the normal starting setting")
            menu("508", "TX Delay", "Leave the normal 200 ms default initially")
            menu("981 / 982", "GPS / APRS output", "Separate from KISS; do not change these just to route KISS")
            Text("Select KISS 12/96 on the handheld before connecting. Menu 983 chooses the interface; it does not by itself select KISS mode. Menu numbers above are for TH-D74A/E.").font(.footnote).foregroundStyle(.secondary)
        }
        Section("iPhone → B.B. Link → Kenwood") {
            guide("1 · Pair the adapter with the radio", "Power the adapter and radio. In B.B. Link Configurator choose the adapter, put the Kenwood in Pairing Mode (934), choose Paired Radio and accept the radio’s pairing prompt.")
            guide("2 · Release the adapter", "Fully close Configurator and other apps using B.B. Link. The iPhone connects to the adapter in Skywave; it does not pair directly with the Kenwood’s Classic serial connection.")
            guide("3 · Connect in Skywave", "Open APRS → B.B. Link, scan and select the adapter with transmit off. Confirm both adapter and radio connection status. Read Packet Settings, when available, to inspect the actual band, frequency and speed.")
            Text("If you want to control frequency only on the handheld, review the adapter’s Control Frequency option in Configurator. Turning it off disables the adapter’s automatic frequency-control behavior; optional app setup depends on the adapter’s capabilities.").font(.callout)
        }
        Section("Mac → Kenwood Bluetooth") {
            Text("Stop the phone’s B.B. Link session and power off the adapter before switching owners. Pair the radio in macOS Bluetooth settings using Kenwood Pairing Mode (934), then choose Kenwood APRS Map → Connection → Bluetooth on the Mac. Keep Menu 983 on Bluetooth and the radio in KISS 12/96.")
            Text("To view that Mac-owned Bluetooth session on iPhone, use APRS → Through Mac → Radio on Mac → Kenwood. Messages opens shared conversations, Reply and reviewed sending through the Mac’s verified, transmit-enabled Bluetooth session. Read Packet Settings and enable APRS transmit on the Mac first; keep Skywave foreground there. Bluetooth uses one attempt and a 120-second ACK wait. Connection controls and beacon reviews stay on the Mac. Kenwood USB also offers Messages, using its existing bounded retry policy.")
        }
        Section("If it connects but receives nothing") {
            Text("Check the adapter → radio hop, Menu 983, KISS rather than native APRS mode, and the selected data band’s frequency/speed. Close competing clients before reconnecting. Radio settings and the app’s outgoing callsign/path are separate.")
        }
        Section("References") {
            Link("Kenwood TH-D74A/E manual · menu tables", destination: URL(string: "https://www.kenwood.com/usa/Support/pdf/TH-D74A_D74E.pdf")!)
            Link("B.B. Link · pairing and Control Frequency", destination: URL(string: "https://github.com/islandmagic/bb-link#operating-instructions")!)
            Text("Menu references checked December 2, 2026. Skywave connection recommendations describe the supported TH-D74 workflow; other Kenwood models need their own verified setup.").font(.footnote).foregroundStyle(.secondary)
        }
    }
    @ViewBuilder private var radtel: some View {
        Section("Two Bluetooth jobs") {
            Text("Skywave’s Radtel integration uses Ferrite firmware. Link reads identity/state and supports reviewed controls; KISS carries APRS packets. Choose one job for the Bluetooth endpoint at a time. The stock Radtel firmware uses different menus.")
        }
        Section("Menu quick reference") {
            menu("0 9 2 1", "Bluetooth", "On")
            menu("0 9 2 2", "Bluetooth status", "Inspect the current link")
            menu("0 5 3", "APRS mode", "Off for Bluetooth Link, or KISS for packets")
            menu("0 5 8", "KISS port", "Bluetooth for direct phone/Mac Bluetooth APRS")
            menu("0 5 4", "APRS frequency", "Match your local packet network")
            menu("0 5 6 3", "APRS power", "Use an appropriate power for your path and antenna")
            menu("0 9 2 3", "Cable Port", "Link for a separate USB state/settings session")
            Text("From Home, press MENU then the digits shown, including the initial 0. These are Ferrite 0.9.x paths; the linked current manual is 0.9.9. Match labels on your installed version; this guide does not require a firmware update.").font(.footnote).foregroundStyle(.secondary)
        }
        Section("First verify Bluetooth Link") {
            guide("1 · Free the endpoint", "Stop Bluetooth APRS and close other Bluetooth owners, including Ferrite Console. Turn KISS off Bluetooth on the handheld: APRS mode Off, or keep KISS assigned to Cable.")
            guide("2 · Connect & Read", "On iPhone choose Radio → Receiver → Radtel · Direct Bluetooth. Scan Bluetooth and use Connect & Read to verify the hardware identity. Use the radio’s configured PIN if asked. Scan/connect inside Skywave; this workflow needs no separate iOS Bluetooth pairing step.")
        }
        Section("Then use Bluetooth KISS") {
            guide("3 · Stop Link", "Stop that Bluetooth Link state session. On the handheld select KISS port Bluetooth (0 5 8) and APRS mode KISS (0 5 3). Confirm the APRS frequency, modem and power on the radio.")
            guide("4 · Start receive-only", "Open APRS → Radtel, select the verified radio/endpoint, confirm the port and start Bluetooth KISS with transmit off. A BLE connection alone does not prove packet routing; wait for valid packets.")
            guide("5 · Review before transmitting", "Set the app’s station callsign/SSID and path separately from the radio’s native APRS fields. Enable the needed beacon/message permission, then review. KISS cannot read back frequency, modem or power.")
        }
        Section("Keep the two ports separate") {
            Text("An independently verified USB Link for the same radio can remain open while Bluetooth carries KISS, provided the cable is set to Link and no other app owns it. To return Bluetooth to Link, stop Bluetooth APRS first and move KISS off Bluetooth on the handheld. Skywave does not switch ports automatically.")
            Text("For Through Mac, verify/select the Radtel on the Mac, then use APRS → Through Mac → Radio on Mac → Radtel on iPhone. Use Start Radtel APRS to confirm a verified Mac connection, then choose receive-only or the reviewed transmit permissions. Use Stop Radtel APRS to end the shared connection. Direct phone transmit access resets when the phone leaves the foreground.")
        }
        Section("Features by connection") {
            guide("iPhone · Bluetooth Link", "Use Radio → Radtel · Direct Bluetooth for live state and supported VFO tuning and squelch controls. Inspect APRS setup; reviewed changes require supported firmware and radio state.")
            guide("iPhone · Bluetooth KISS", "Use APRS → Radtel for maps, packets, history, messages and reviewed beacons. Position beacons can use the iPhone’s location. This endpoint cannot also provide Link state or native radio GPS.")
            guide("iPhone · Through Mac", "Use the Mac’s verified USB or Bluetooth KISS connection for Radtel APRS, including session start/stop, reviewed beacons and messages. Cable audio is not relayed to iPhone.")
            guide("Mac · USB/Bluetooth Link", "Receiver Desk provides live state and supported, reviewed controls. USB Link with firmware advertising cable audio also supports listening, WAV recording and audio spectrum/waterfall. GNSS Lab reads native radio GPS on the Mac through an already-open verified USB or Bluetooth Link.")
        }
        Section("References") {
            Link("Ferrite user guide · Bluetooth, APRS and menu map", destination: URL(string: "https://ferritefw.dev/manual/")!)
            Text("Menu references checked December 2, 2026, alongside Skywave’s verified Ferrite Link/KISS workflow. If the menu labels differ, consult the guide for your installed firmware before changing routing.").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private func guide(_ title: String, _ text: String) -> some View {
    VStack(alignment: .leading, spacing: 5) {
        Text(title).font(.headline)
        Text(text)
    }.padding(.vertical, 3)
}
private func menu(_ number: String, _ title: String, _ setting: String) -> some View {
    VStack(alignment: .leading, spacing: 5) {
        Text("\(number) · \(title)").font(.body.monospaced()).bold()
        Text(setting).foregroundStyle(.secondary)
    }.padding(.vertical, 3).textSelection(.enabled)
}
