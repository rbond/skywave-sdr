#!/usr/bin/env python3
"""Check the packaged host/widget and Siri metadata before TestFlight upload."""
import argparse
import json
import plistlib
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('archive', type=Path)
args = parser.parse_args()
app = args.archive / 'Products/Applications/SkywaveRemote.app'
widget = app / 'PlugIns/SkywaveLiveActivity.appex'
read_info = lambda bundle: plistlib.loads((bundle / 'Info.plist').read_bytes())
host = read_info(app)
extension = read_info(widget)
assert host['CFBundleVersion'] == extension['CFBundleVersion']
assert host['CFBundleShortVersionString'] == extension['CFBundleShortVersionString']
assert host['NSSupportsLiveActivities'] is True
assert host['UIBackgroundModes'] == ['audio']
assert 'skywave-remote' in host['CFBundleURLTypes'][0]['CFBundleURLSchemes']
assert extension['NSExtension']['NSExtensionPointIdentifier'] == 'com.apple.widgetkit-extension'
for bundle in [app, widget]:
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
