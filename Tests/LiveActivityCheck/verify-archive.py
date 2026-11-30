#!/usr/bin/env python3
"""Check the packaged host/widget and Siri metadata before TestFlight upload."""
import argparse
import json
import plistlib
import subprocess
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('archive', type=Path)
parser.add_argument('--require-satellite-widget', action='store_true', help='Verify host/widget App Group signing and provisioning')
parser.add_argument('--require-widget-map', action='store_true', help='Also verify matching offline land resources in host and widget')
parser.add_argument('--require-weather', action='store_true', help='Verify WeatherKit signing/provisioning in host and widget')
parser.add_argument('--require-aprs', action='store_true', help='Verify Bluetooth background receive and APRS purpose text')
parser.add_argument('--require-open-control', action='store_true', help='Verify authenticated iOS 18 launcher metadata in both bundles; appearance needs a device check')
args = parser.parse_args()
app = args.archive / 'Products/Applications/SkywaveRemote.app'
widget = app / 'PlugIns/SkywaveLiveActivity.appex'
read_info = lambda bundle: plistlib.loads((bundle / 'Info.plist').read_bytes())
host = read_info(app)
extension = read_info(widget)
assert host['CFBundleVersion'] == extension['CFBundleVersion']
assert host['CFBundleShortVersionString'] == extension['CFBundleShortVersionString']
assert host['NSSupportsLiveActivities'] is True
assert 'audio' in host['UIBackgroundModes']
assert set(host['UIBackgroundModes']) <= {'audio', 'bluetooth-central'}
if args.require_aprs:
    assert 'bluetooth-central' in host['UIBackgroundModes']
    assert 'B.B. Link' in host['NSBluetoothAlwaysUsageDescription']
    print('PASS: packaged APRS Bluetooth background mode and permission text; existing background audio retained')
assert 'skywave-remote' in host['CFBundleURLTypes'][0]['CFBundleURLSchemes']
assert extension['NSExtension']['NSExtensionPointIdentifier'] == 'com.apple.widgetkit-extension'
for bundle in [app, widget]:
    if args.require_satellite_widget or args.require_widget_map or args.require_weather:
        entitlements = plistlib.loads(subprocess.run(['codesign', '-d', '--entitlements', ':-', str(bundle)], capture_output=True, check=True).stdout)
        profile = plistlib.loads(subprocess.run(['security', 'cms', '-D', '-i', str(bundle / 'embedded.mobileprovision')], capture_output=True, check=True).stdout)
        expected = ['group.com.skywave.sdr.remote']
        assert entitlements.get('com.apple.security.application-groups') == expected, f'Missing signed widget group: {bundle.name}'
        assert profile['Entitlements'].get('com.apple.security.application-groups') == expected, f'Missing provisioned widget group: {bundle.name}'
        print(f'PASS {bundle.name}: matching signed/provisioned satellite widget App Group')
        if args.require_weather:
            assert entitlements.get('com.apple.developer.weatherkit') is True, f'Missing signed WeatherKit entitlement: {bundle.name}'
            assert profile['Entitlements'].get('com.apple.developer.weatherkit') is True, f'Missing provisioned WeatherKit entitlement: {bundle.name}'
            print(f'PASS {bundle.name}: signed/provisioned WeatherKit access')
    metadata = json.loads((bundle / 'Metadata.appintents/extract.actionsdata').read_text())
    action = metadata['actions']['PauseSkywaveAudioIntent']
    title = action['title']['key']
    description = action['descriptionMetadata']['descriptionText']['key']
    # Apple's 90626 processing rejection is case insensitive, and applies to
    # generated Siri metadata even for an action only used by a Live Activity.
    for text in [title, description]:
        assert 'iphone' not in text.casefold(), f'Invalid Siri metadata in {bundle.name}: {text}'
    assert action['isDiscoverable'] is False, 'Internal session IDs should not appear in Shortcuts'
    assert action['openAppWhenRun'] is False
    print(f'PASS {bundle.name}: build {host["CFBundleVersion"]}; valid host/widget setup; packaged Pause title/description and internal-only discovery')
    if args.require_open_control:
        launch = metadata['actions']['OpenSkywaveIntent']
        assert launch['openAppWhenRun'] is True
        assert launch['authenticationPolicy'] == 1 and launch['isAuthPolExplicit'] is True
        assert launch['availabilityAnnotations']['LNPlatformNameIOS']['introducedVersion'] == '18.0'
        assert 'com.apple.link.systemProtocol.OpenEntity' in launch['systemProtocols']
        for text in [launch['title']['key'], launch['descriptionMetadata']['descriptionText']['key']]:
            assert 'iphone' not in text.casefold(), f'Invalid launcher Siri metadata in {bundle.name}'
        assert read_info(bundle)['MinimumOSVersion'] == '17.0', 'Launcher must not raise the existing app/widget deployment target'
        # The launcher uses an OS-provided SF Symbol. A packaged custom symbol
        # check passed for build 29 despite the icon being blank on the phone.
        print(f'PASS {bundle.name}: authenticated iOS 18 foreground launcher and original iOS 17 minimum; control icon requires a physical-device check')
if args.require_widget_map:
    host_map = app / 'SatelliteOfflineLand.geojson'
    widget_map = widget / 'SatelliteOfflineLand.geojson'
    assert host_map.is_file() and widget_map.is_file(), 'Missing offline map in host or widget'
    assert host_map.read_bytes() == widget_map.read_bytes(), 'Host/widget land resources do not match'
    assert len(json.loads(widget_map.read_text())['features']) > 0, 'Empty offline land resource'
    print('PASS: widget bundles the same offline land outlines as the app')
