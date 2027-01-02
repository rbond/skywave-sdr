#!/bin/bash
set -euo pipefail

usage() {
    echo "Usage: $0 [--both|--with-atsc|--without-atsc] [version] [build-number]"
    echo "       $0 --deliver version build-number [--dry-run]"
    echo "Delivery saves the release, rotates DMGs and applies local application retention."
    echo "Developer ID signing is required. Notarization uses Xcode or SKYWAVE_NOTARY_PROFILE."
}
root="$(cd -- "$(dirname -- "$0")/.." && pwd)"
variant="${1:---both}"
case "$variant" in
    --deliver)
        [[ $# == 3 || ( $# == 4 && "$4" == --dry-run ) ]] || { usage >&2; exit 2; }
        exec python3 -B "$root/Tools/deliver_installers.py" "$2-build-$3" "${@:4}"
        ;;
    --both|--with-atsc|--without-atsc) ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac
version="${2:-0.6.0}"
build="${3:-68}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[0-9]+$ && $# -le 3 ]] || { usage >&2; exit 2; }
skip_notarization="${SKYWAVE_SKIP_NOTARIZATION:-0}"
[[ "$skip_notarization" == 0 || "$skip_notarization" == 1 ]] || { echo "SKYWAVE_SKIP_NOTARIZATION must be 0 or 1." >&2; exit 2; }
if [[ "$skip_notarization" == 1 && "$variant" == --both ]]; then
    echo "Choose one explicit edition when skipping notarization." >&2; exit 2
fi
if [[ "$skip_notarization" == 1 && -n "${SKYWAVE_NOTARIZED_APP:-}" ]]; then
    echo "Do not combine notarized-app repackaging with skipped notarization." >&2; exit 2
fi
cd "$root"
source_commit="$(git rev-parse HEAD)"
work="$root/.build/installer-current"
output="$root/.build/releases/$version-build-$build"
signing_identity="${SKYWAVE_SIGNING_IDENTITY:-Developer ID Application: Robert Bond (44R8K53EEV)}"
signing_team="${SKYWAVE_SIGNING_TEAM:-44R8K53EEV}"
source_tools="${SKYWAVE_DECODER_TOOLS:-$root/.build/m2-package/image/Skywave SDR.app/Contents/Resources/DecoderTools}"
wsjtx="${SKYWAVE_WSJTX_APP:-$root/.build/tools/wsjt-x/wsjtx.app}"
samples="${SKYWAVE_WSJTX_SAMPLES:-$root/.build/tools/wsjt-x/source/samples}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$work" "$output"
for sample in FT8/210703_133430.wav FT4/000000_000002.wav WSPR/150426_0918.wav; do
    if [[ ! -s "$samples/$sample" ]]; then
        echo "Set SKYWAVE_WSJTX_SAMPLES to the WSJT-X source samples directory (missing $sample)." >&2
        exit 1
    fi
done
if [[ ! -d "$source_tools" || ! -x "$wsjtx/Contents/MacOS/jt9" ]]; then
    echo "Set SKYWAVE_DECODER_TOOLS to the staged DecoderTools folder and SKYWAVE_WSJTX_APP to WSJT-X.app." >&2
    exit 1
fi
if [[ ! -x "$source_tools/wsjt-x/wsprd-arm64/wsprd" ]]; then
    echo "The staged DecoderTools folder must include the Apple Silicon WSPR decoder." >&2
    exit 1
fi
acars_tools="$source_tools/acars"
if [[ ! -x "$acars_tools/bin/acarsdec" ]]; then acars_tools="$root/.build/tools/acars"; fi
if [[ ! -x "$acars_tools/bin/acarsdec" || ! -s "$acars_tools/source/acarsdec.tar.gz" ||
      ! -s "$acars_tools/source/cJSON.tar.gz" ]]; then
    echo "Build the ACARS decoder and its source archives with Tools/AviationData/build-acars.sh." >&2
    exit 1
fi
stage="$(mktemp -d "$work/stage.XXXXXX")"
cleanup() {
    local result=$?
    if [[ "$result" == 0 ]]; then rm -rf -- "$stage";
    else printf 'Packaging stopped; staged files retained at %s\n' "$stage" >&2; fi
}
trap cleanup EXIT

# Keep jt9 and its linked libraries. The WSJT-X GUI and its plug-ins are unnecessary for receive decoding.
python3 - "$wsjtx/Contents" "$stage/jt9-arm64" <<'PY'
from pathlib import Path
import os
import shutil
import subprocess
import sys

source, output = (Path(path).resolve() for path in sys.argv[1:])
exe = source / "MacOS/jt9"
todo = [exe]
seen = set()
while todo:
    path = todo.pop()
    if path in seen:
        continue
    seen.add(path)
    relative = path.relative_to(source)
    dest = output / ("bin/jt9" if path == exe else relative)
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(path, dest)
    links = subprocess.check_output(["otool", "-L", str(path)], text=True).splitlines()[1:]
    for line in links:
        link = line.strip().split(" (compatibility version", 1)[0]
        if link.startswith(("/System/Library/", "/usr/lib/")):
            continue
        for token, base in (("@executable_path", exe.parent), ("@loader_path", path.parent), ("@rpath", source / "Frameworks")):
            if link.startswith(token + "/"):
                dependency = Path(os.path.normpath(str(base) + link[len(token):]))
                if dependency.is_relative_to(source) and dependency.is_file():
                    todo.append(dependency)
                    break
        else:
            raise SystemExit(f"Unmapped WSJT-X dependency: {link}")
PY
"$stage/jt9-arm64/bin/jt9" --help > "$stage/jt9-help.txt"
for mode in ft8 ft4 jt4 jt9 jt65 q65 fst4 fst4w msk144; do
    grep -Eq -- "(^|[[:space:]])--${mode}([[:space:]]|$)" "$stage/jt9-help.txt"
done

package() {
    local edition="$1" derived="$2" label="$3" receiver="$4"
    local image="$stage/$edition" app plist tools helper dmg
    local compile_condition=""
    if [[ "$edition" == without-ATSC ]]; then compile_condition="SKYWAVE_WITHOUT_ATSC"; fi
    if [[ -n "${SKYWAVE_NOTARIZED_APP:-}" ]]; then
        [[ "$variant" != --both ]] || { echo "Repackage a notarized app with one explicit edition." >&2; return 1; }
        mkdir "$image"
        app="$image/Skywave SDR.app"
        ditto "$SKYWAVE_NOTARIZED_APP" "$app"
        plist="$app/Contents/Info.plist"
        tools="$app/Contents/Resources/DecoderTools"
        dmg="$stage/$label.dmg"
    else
    if [[ "${SKYWAVE_REUSE_BUILD:-0}" != 1 ]]; then
        if ! xcodebuild -project SkywaveSDR.xcodeproj -scheme SkywaveSDR -configuration Release \
            -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" \
            MACOSX_DEPLOYMENT_TARGET=27.2 CODE_SIGNING_ALLOWED=NO SWIFT_ACTIVE_COMPILATION_CONDITIONS="$compile_condition" \
            build > "$work/xcode-$edition.log" 2>&1; then
            tail -45 "$work/xcode-$edition.log" >&2
            return 1
        fi
    fi
    mkdir "$image"
    app="$image/Skywave SDR.app"
    ditto "$derived/Build/Products/Release/SkywaveSDR.app" "$app"
    plist="$app/Contents/Info.plist"
    tools="$app/Contents/Resources/DecoderTools"
    dmg="$stage/$label.dmg"
    mkdir -p "$tools"
    for helper in "$source_tools"/*; do
        if [[ "${helper##*/}" == acars ]]; then continue; fi
        if [[ "$edition" == without-ATSC && "${helper##*/}" == broadcast-tv ]]; then continue; fi
        ditto "$helper" "$tools/${helper##*/}"
    done
    ditto "$acars_tools" "$tools/acars"
    ditto "$stage/jt9-arm64" "$tools/wsjt-x/jt9-arm64"
    test -x "$tools/wsjt-x/wsprd-arm64/wsprd"
    env -u DYLD_LIBRARY_PATH -u DYLD_FALLBACK_LIBRARY_PATH PATH=/usr/bin:/bin \
        "$tools/wsjt-x/jt9-arm64/bin/jt9" --help > "$stage/packaged-jt9-$edition.txt"
    for mode in ft8 ft4; do
        grep -Eq -- "(^|[[:space:]])--${mode}([[:space:]]|$)" "$stage/packaged-jt9-$edition.txt"
    done
    if [[ "$edition" == with-ATSC ]]; then
        test -x "$tools/broadcast-tv/runtime/bin/python"
        test -f "$app/Contents/Resources/ATSCDecode.py"
    else
        rm -f -- "$app/Contents/Resources/ATSCDecode.py"
        test ! -e "$tools/broadcast-tv"
    fi

    /usr/libexec/PlistBuddy -c "Add CFBundleShortVersionString string $version" "$plist" 2>/dev/null ||
        /usr/libexec/PlistBuddy -c "Set CFBundleShortVersionString $version" "$plist"
    /usr/libexec/PlistBuddy -c "Add CFBundleVersion string $build" "$plist" 2>/dev/null ||
        /usr/libexec/PlistBuddy -c "Set CFBundleVersion $build" "$plist"
    /usr/libexec/PlistBuddy -c "Add SkywaveSourceCommit string $source_commit" "$plist" 2>/dev/null ||
        /usr/libexec/PlistBuddy -c "Set SkywaveSourceCommit $source_commit" "$plist"
    fi
    test "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$plist")" = "$version"
    test "$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$plist")" = "$build"
    test "$(/usr/libexec/PlistBuddy -c 'Print SkywaveSourceCommit' "$plist")" = "$source_commit"
    if [[ "$edition" == with-ATSC ]]; then test -d "$tools/broadcast-tv";
    else test ! -e "$tools/broadcast-tv"; fi
    test -f "$app/Contents/Resources/AppIcon.icns"
    test -f "$app/Contents/Resources/SatelliteOfflineLand.geojson"
    test -f "$app/Contents/Resources/SatelliteKit-LICENSE.txt"
    test -f "$app/Contents/Frameworks/librtlsdr.0.dylib"
    test ! -e "$app/Contents/Resources/FCCNearby.sqlite"
    test "$(lipo -archs "$app/Contents/MacOS/SkywaveSDR")" = arm64
    if [[ "$edition" == with-ATSC ]]; then
        # The SwiftUI AVKit overlay alone does not load AVPlayerView's native
        # framework; catch the post-lock playback abort before shipping an image.
        otool -L "$app/Contents/MacOS/SkywaveSDR" | grep -F '/System/Library/Frameworks/AVKit.framework/' > /dev/null
    fi
    if [[ -n "${SKYWAVE_NOTARIZED_APP:-}" ]]; then
        xcrun stapler validate "$app"
        spctl --assess --type execute --verbose=2 "$app"
    else
    python3 "$root/Tools/sign_macos.py" "$app" --identity "$signing_identity" \
        --team "$signing_team" --entitlements "$root/Config/MacRelease.entitlements"
    python3 "$root/Tools/check_macos_decoders.py" "$app" "$edition" \
        "$output/decoder-checks-$edition" "$samples"
    if [[ "$skip_notarization" != 1 ]]; then
        local notary_args=()
        if [[ -n "${SKYWAVE_NOTARY_PROFILE:-}" ]]; then notary_args=(--profile "$SKYWAVE_NOTARY_PROFILE"); fi
        python3 "$root/Tools/notarize_macos.py" "$app" --identity "$signing_identity" \
            --team "$signing_team" --work "$output/notarization-$edition" ${notary_args[@]+"${notary_args[@]}"}
    fi
    fi
    python3 "$root/Tools/sign_macos.py" "$app" --identity "$signing_identity" \
        --team "$signing_team" --entitlements "$root/Config/MacRelease.entitlements" --verify-only

    ln -s /Applications "$image/Applications"
    cp "$root/Tools/install_skywave.sh" "$image/Install Skywave SDR.command"
    chmod +x "$image/Install Skywave SDR.command"
    local signature_note="This app is signed with Robert Bond's Developer ID and notarized by Apple."
    if [[ "$skip_notarization" == 1 ]]; then
        signature_note="This app is signed with Robert Bond's Developer ID. Apple notarization was skipped for this edition."
    fi
    cat > "$image/Install Skywave SDR.txt" <<INSTALL
Skywave SDR $version ($build)
Apple Silicon · macOS 27.2 · $edition
Source commit: $source_commit

Stop sharing, finish any recordings and quit Skywave before installing.
Drag Skywave SDR.app into Applications, then eject the image.
This replaces an existing copy of Skywave SDR.app. Both layouts share data.
Alternatively, run Install Skywave SDR.command from the mounted image.
$signature_note
macOS may ask you to confirm opening an app downloaded from the Internet.

$receiver

Digital Modes uses the bundled WSJT-X decoding helpers. The Nearby window can
download FCC data after installation.

Choose View → Receiver Layout → Studio to try the Studio layout.
Select Classic from the same menu to switch back. The Mac and iPhone
remember their own layout choices.

Open Receiver Desk → Workspace → SSTV Decode to receive slow-scan TV.
Use a live analog SDR or choose Microphone near a radio speaker. Leave
SSTV mode on Automatic or choose a known mode before starting. For a full
picture, start before the opening tones. If you join late, wait for a few
line sync pulses. After a fade, Skywave keeps the picture and tries to
recover sync for up to 12 seconds. Use Save PNG or Share to keep the picture.

Open Settings → Skywave Live on the Mac to select a relay and share a
receiver's spectrum. Use the publisher token for the selected environment.
Audio and station sharing are separate choices. Choose Stop Sharing to
end the feed. Quitting the Mac app also ends sharing.

SDRplay receivers require the separately installed SDRplay Hardware API 3.15.
Skywave Remote on iPhone and Skywave TV are optional companions.
Pair them through Workspace → iPhone Remote on this Mac.
With a stereo-capable Skywave Remote, Broadcast FM sends 48 kHz stereo
when the stereo pilot locks and HD Radio sends 44.1 kHz stereo. Force Mono
on the Mac keeps FM in mono. Voice and older clients continue in mono.
On supported iPhones, expand Audio diagnostics in the Live layout while
listening to check channel levels, buffering and estimated playback delay.

HD Weather/Traffic places received HERE images over online or downloaded maps.
Use Image Only to inspect transparency, associate downloaded areas with saved
locations, and pin a known-good HD station for next time. This viewer is Mac-only.
Mac APRS maps add Center on My Location and zoom controls. Explicit location
requests move only the map; they do not change a beacon position.
Receiver Setup adds feature guides and offline Kenwood support manuals.
Stopping Cockpit Weather refreshes receiver discovery so SDRplay remains visible.

APRS-IS: open APRS-IS Map in the Mac sidebar, then Connection & feed to set
your station callsign/SSID and listening area or followed callsigns. Receive Only
is the default. Enable Transmit, save your issued/existing passcode in this
Mac's Keychain, then connect and wait for Transmit Ready before sending.
Use a distinct callsign/SSID for each active app or radio; the passcode applies
to the base callsign. Custom servers are under Advanced; the default is
noam.aprs2.net:14580. Feed presets, watchlists/quiet-return alerts and live
Apply Feed changes stay independent of the radio connections.

On Mac choose Activity -> Beacon, then Beacon Now. On direct iPhone APRS-IS
choose Show -> Beacon. Enter coordinates or explicitly request current location,
choose a full APRS symbol/comment and review the public position/Internet route
before Send Beacon Once. The receive area and map center never set a beacon
position. Configure automatic beaconing offers explicitly reviewed, timed
Internet sessions using entered coordinates or requested GPS, with interval or
movement-aware timing and a visible Stop control. Leaving that APRS-IS page,
backgrounding the phone, disconnecting, sleep or losing transmit readiness ends
the session; it never restarts automatically. Stale or inaccurate GPS pauses
automatic sends. Sent Beacon History offers separate submitted-position trails
and CSV/TNC2/GPX exports; history never replays transmissions.

Activity -> Messages (iPhone Show -> Messages) groups personal conversations by
exact callsign/SSID with local unread state, search, replies and recent recipients.
Supported radio and Internet pages share Connection and station, Conversations,
Compose and collapsed Connection-specific settings. Review Message freezes the
sender, recipient, text and route; Send Message submits from that separate review.
Recipient acknowledgements/rejections, bounded retries and cancellation retain
each source's existing policy.
Automatic acknowledgements require a separate connection-scoped opt-in.
Internet submission does not confirm recipient delivery or an RF broadcast.
Skywave does not gate Internet packets to RF; Kenwood/Radtel send routes and
permissions remain independent. Through Mac's Internet view remains read-only;
use the native Mac or direct iPhone APRS-IS connection to send.
Phone Internet reception/transmission is foreground-only: backgrounding stops
its connection, pending reviews/retries and ACK permission, with explicit
reconnect required on return. Mac Disconnect, sleep and quitting cancel pending
sends; closing a Mac map window keeps its app-owned listener running.

APRS maps include full received symbols, follow-selected/fit-tracked controls,
input/age/type filters and optional APRS-IS overlays on radio maps. iPhone maps
use compact Map Filters sheets and readable content-sized controls. Offline Maps
downloads an explicit area to that device; downloads do not change radio routes,
connect a feed or publish a position. Packet/station Activity icons show the
reported packet symbol or retained station-position symbol respectively.

Song Identification: click the music note between Replay and Mute in Receiver
Desk, or open Window -> Song Identification. On iPhone, tap the music note
beside the selected SDR in Radio; Live Audio sits directly below Tune.
Identify Song matches the current live FM/AM/HD Radio without pausing audio,
including while the Mac is muted. The phone uses its selected receiver.
ShazamKit uses the existing decoded PCM to create a catalog fingerprint;
no microphone, I/Q upload or recording file is used. Replay and handheld/direct
Bluetooth audio are outside this version. The Mac App ID must have ShazamKit
service access enabled; no ShazamKit setup or API key is needed on the phone.

Optional About This Song details use the OpenAI API key saved at the top of
Skywave SDR -> Settings on this Mac. The key stays in the Mac Keychain. Only
matched song/artist text is sent to OpenAI on request; normal API usage applies.
Recognition works without a key. Dismissing a phone query keeps Live Audio and
other Mac/phone identification requests running.
Open Workspace → iPhone Remote on this Mac and enable remote access after each
launch. Allow Local Network/incoming connections if prompted, then pair from
the phone's top-right gear -> Connect to Mac using this Mac's pairing key. Keep
the Mac awake and both devices on the same local network. Digital Modes runs
on the Mac; no separate WSJT-X installation is needed.

For a Kenwood USB connection, select its serial/audio devices on this Mac.
Audio-input permission is required for Kenwood voice/digital audio; configure
the APRS port and callsign/path here before using phone APRS/beacons.

Kenwood Bluetooth connects directly to an already-paired TH-D74 for APRS and
reviewed Packet Setup. B.B. Link remains the direct iPhone transport. APRS Tools
adds saved history/export, station favorites/trails, reviewed messages, optional
message notifications, listening recovery and connection health. Through Mac
offers conversations, Reply and reviewed sending over the existing verified
USB/Bluetooth session, with the Mac's transmit permission and matching peer ACKs.
Bluetooth keeps one attempt/120-second ACK wait and requires Mac foreground;
USB keeps up to four attempts within 330 seconds. Connection changes invalidate
reviews; leaving Through Mac cancels phone-owned attempts without stopping the
shared radio. Internet and radio sent-beacon histories are independent; Mac USB,
Bluetooth and Radtel logs retain up to 500 attempts. Through Mac RF history is a
read-only capture of at most 30 newest records, with capture time and total count.
Handed to TNC describes a completed host write, not confirmed RF delivery.
Automatic ACKs remain a separate Mac opt-in. Stop another Kenwood
session before changing features; USB and Bluetooth share ownership protection.

Radtel RT-950 Pro running Ferrite v0.9.8 adds Receiver Setup discovery, verified
USB/Bluetooth radio identity, live A/B/C state, diagnostics and reviewed VFO
tuning in Receiver Desk. Shared Receiver activity remains visible above the
Radtel panel. One physical radio can have multiple connection options; names
alone never merge radios. Kenwood USB/audio/Bluetooth associations are explicit
in Receiver Setup, while native SDR identities and ownership share the registry.
Mac Kenwood Bluetooth discovery recovers when macOS omits an SDP callback.

On iPhone, Radio -> Radtel connects directly over BLE, without B.B. Link or
pairing in iPhone Settings. Stop other Radtel Bluetooth clients before
connecting; Mac USB may stay connected. Use Auto/Link for radio controls and
GPS reads; use a separately selected KISS endpoint for APRS. Reviewed VFO tuning
and selected-band squelch verify fresh radio state and read back the result.
Squelch temporarily selects the chosen VFO, then restores active band/Home.
Saved channels are not edited. Stop does not undo applied tuning.

Radtel APRS supports Mac USB or Bluetooth and direct iPhone Bluetooth KISS,
with per-radio station/history tools, reviewed beacons and opt-in two-way
messages. Through Mac -> Radtel also offers Start/Stop with verified endpoint
and manual KISS confirmation, receive-only defaults and separate beacon/message
permissions. Stopping ends the shared Mac/all-phones connection. Reviewed APRS setup reads normal user firmware; full writes/port
handoff require firmware advertising the optional command capability. Link
and KISS stay exclusive on each endpoint. Movement-aware beaconing requires
a reviewed session and fresh positions. Choose a timed session or Indefinite
(until stopped); Stop, sleep and connection/source changes still end the arm. iPhone sends only while
foregrounded and never restores a transmit arm automatically.

Mac GNSS Lab can read the Ferrite radio's native GPS fix over verified Link,
including reported satellite count. Unsupported per-satellite details are
labeled unavailable. Mac USB cable audio uses the existing Link, with explicit
Start/Stop and WAV recording, spectrum/waterfall and independent control-band
selection. Cable audio/recording remains Mac-only and is not relayed to iPhone.

Signal Controls scrolls below gain/channel width to noise reduction, pulse
blanking, automatic/manual audio notches, audio passband and voice presets.
SDRplay also offers MW/FM broadcast notch, IF bandwidth and vendor DC/IQ
corrections; supported RTL tuners offer hardware bandwidth. The selected
receiver's tuner/LNA/IF gains and processing settings are shared with iPhone
build 44. About Signal Controls explains custom Skywave DSP, SpeexDSP, Apple
vDSP and hardware behavior. Reset Filters leaves receiver gain unchanged.
Digital decoder inputs retain their required processing profiles.

APRS health labels valid reception in the last ten minutes as recent, separately
from the local connection and matched peer ACK/rejection. Packet setup summaries
show each source's settings and limits without reading/tuning the radio.
iPhone Radio Setup and widget help are in the top-left hamburger menu. Radio
Live Activity distinguishes a paused activity from confirmed Mac/audio state.

Selected Mac stations show a compact action strip for Inspect Reception,
Favorite/Unfavorite and Message. RTL-SDR/SDRplay show only Inspect and Favorite.
Packet origins and sending routes identify the actual input/transmit transport.

Current APRS Tools also include Diagnostics & Support, Reception Inspector,
Contacts/Quick Messages, Station Watchlist Alerts, Telemetry and Bulletins.
USB packet inputs and SDR reception share receive-side station/history tools;
SDR inputs remain receive-only. Phone Through Mac telemetry/bulletin views use
complete relevant packets from the latest 60 relayed entries when available.
Contacts/watchlists are local to each device. Diagnostics exports a previewed,
payload-free report and does not enable adapter debug logging or operate a radio.

GNSS Lab offers Kenwood USB GPS and Kenwood Bluetooth GPS. Bluetooth GPS is
receive-only: stop APRS and leave KISS, enable GPS (400) and PC output (405),
and set GPS output (981) to Bluetooth. Enable RMC/GGA and GSA/GSV in Menu 406.
WSPR/digital-mode audio continues using USB. Receiver Desk's top activity bars
show Kenwood and Radtel USB/Bluetooth GPS sessions, their current state, Open GNSS
Lab and Stop. Kenwood bars remain until close/settings restoration finishes.
Radtel GPS Stop preserves its shared Link and independent APRS connection.

Satellite Pass Planner includes offline pass maps, live predicted position,
receive-Doppler worksheets, sunlight/eclipse indicators and named observing
locations with automatic or manual site time zones. Refresh Satellite Catalog
on the Mac, then Download from Mac in the iPhone Satellites tab. Saved locations
and passes work offline; the ISS 437.800 MHz FM voice repeater is retained.
Ranked passes, What Can I Work Tonight?, native one-hour saved-pass reminders
and a live tracking dashboard help prepare and work an upcoming pass.

Weather at pass time uses Apple WeatherKit for hourly temperature, rain chance,
wind/gusts and cloud cover at the saved observing site. Weather refresh needs
internet; its short-lived cache expires separately from offline pass tracking.
The embedded Developer ID WeatherKit profile covers other Macs without device
registration. Skywave Remote 0.1.0 (22) adds phone pass weather and compact
weather next to the large Home Screen widget's offline map.

Emcom -> NWS Location Weather provides nearby station observations, the next
24 forecast hours and original official NWS alert text for supported U.S.
locations. Choose the planning site or a saved location and Refresh online.
This Mac-only window shows observation/update times; it does not monitor alerts
or send weather notifications while closed.

Emcom -> AUXFOG Field Guide downloads CISA's June 2016 Version 1.1 PDF for
offline reading on the Mac. The reader includes search with highlighting,
contents links, named bookmarks, remembered page, zoom, and PDF import/export.
Download the guide once before heading offline. Imported editions are labeled
separately. This Mac-only addition needs no new iPhone build.

This build also includes separate D-STAR listening and text/data windows, iPhone
D-STAR audio, and Kenwood USB-control recovery after a data session. The Mac
starts D-STAR reception. Restore the radio's USB control settings and acknowledge
the recovery prompt before returning from D-STAR data to APRS or Receiver Setup.
INSTALL
    hdiutil create -srcfolder "$image" -volname "Skywave SDR" -fs HFS+ -format UDZO -imagekey zlib-level=6 "$dmg"
    hdiutil verify "$dmg"
    codesign --force --sign "$signing_identity" --timestamp "$dmg"
    codesign --verify --strict "$dmg"
    if [[ "$skip_notarization" != 1 && -n "${SKYWAVE_NOTARY_PROFILE:-}" ]]; then
        xcrun notarytool submit "$dmg" --keychain-profile "$SKYWAVE_NOTARY_PROFILE" --wait \
            --output-format json > "$output/notarization-$edition/dmg-submission.json"
        python3 - "$output/notarization-$edition/dmg-submission.json" <<'PY'
import json, sys
result = json.load(open(sys.argv[1]))
if result.get("status") != "Accepted":
    raise SystemExit(f"Disk-image notarization failed: {result}")
PY
        xcrun stapler staple "$dmg"
        xcrun stapler validate "$dmg"
    fi
    mv -f -- "$dmg" "$output/$label.dmg"
    printf 'Installer: %s\n' "$output/$label.dmg"
}

if [[ "$variant" != --without-atsc ]]; then
    package with-ATSC "$root/.build/m2-package/xcode" Skywave-SDR-M1-RSP2pro-with-ATSC \
        "The RSP2pro uses the separately installed SDRplay Hardware API 3.15. Broadcast TV uses the RSP2pro."
fi
if [[ "$variant" != --with-atsc ]]; then
    package without-ATSC "$work/xcode-lite" Skywave-SDR-M2-RTL-SDR-without-ATSC \
        "The RTL-SDR Blog V4 uses the receiver libraries bundled with Skywave SDR."
fi
printf 'After all requested editions and their verification records are complete, deliver with %s --deliver %s %s\n' "$0" "$version" "$build"
