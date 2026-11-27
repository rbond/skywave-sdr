#!/usr/bin/env python3
"""Notarize a signed app using a Keychain profile or Xcode's signed-in account."""

import argparse
from datetime import datetime, timezone
from pathlib import Path
import plistlib
import json
import os
import subprocess
import tempfile
import shutil
import time


def run(*args):
    subprocess.run([str(arg) for arg in args], check=True)


def export_options(app, identifier, identity, team):
    options = dict(method="developer-id", destination="upload", signingStyle="manual",
                   signingCertificate=identity, teamID=team,
                   manageAppVersionAndBuildNumber=False, stripSwiftSymbols=False)
    embedded = app / "Contents/embedded.provisionprofile"
    if embedded.is_file():
        profile = plistlib.loads(subprocess.run(
            ["/usr/bin/security", "cms", "-D", "-i", str(embedded)],
            check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout)
        if profile["Entitlements"].get("com.apple.application-identifier") != f"{team}.{identifier}":
            raise SystemExit("The embedded distribution profile does not match this app/team.")
        # WeatherKit's Xcode-managed distribution profile cannot be used with
        # manual export. Let Xcode retain/refresh the required provisioning.
        options["signingStyle"] = "automatic"
        options.pop("signingCertificate")
    return options


def export_notarized(archive, exported):
    deadline = time.monotonic() + 3600
    while True:
        result = subprocess.run(
            ["xcodebuild", "-exportNotarizedApp", "-archivePath", str(archive), "-exportPath", str(exported)],
            text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        (archive.parent / "export-notarized.log").write_text(result.stdout)
        if result.returncode == 0:
            print(result.stdout, flush=True)
            return
        if "is processing and not ready for distribution" not in result.stdout or time.monotonic() >= deadline:
            raise SystemExit(result.stdout)
        print("Apple is processing the app; checking again in 30 seconds.", flush=True)
        time.sleep(30)


def main():
    os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--work", required=True, type=Path)
    parser.add_argument("--identity", required=True)
    parser.add_argument("--team", required=True)
    parser.add_argument("--profile")
    parser.add_argument("--resume-archive", type=Path, help="Finish an existing Xcode upload without resubmitting")
    args = parser.parse_args()
    app = args.app.resolve(strict=True)
    work = args.work.resolve()
    work.mkdir(parents=True, exist_ok=True)
    work = args.resume_archive.resolve().parent if args.resume_archive else Path(tempfile.mkdtemp(prefix="submission-", dir=work))
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    print(f"Notarization records: {work}", flush=True)
    if args.profile and args.resume_archive:
        raise SystemExit("--resume-archive applies only to the Xcode workflow.")
    if args.profile:
        upload = work / "app.zip"
        run("/usr/bin/ditto", "-c", "-k", "--keepParent", app, upload)
        submission = subprocess.run(
            ["xcrun", "notarytool", "submit", str(upload), "--keychain-profile", args.profile,
             "--wait", "--output-format", "json"],
            check=True, text=True, stdout=subprocess.PIPE)
        (work / "submission.json").write_text(submission.stdout)
        result = json.loads(submission.stdout)
        run("xcrun", "notarytool", "log", result["id"], "--keychain-profile", args.profile,
            work / "notarization-log.json")
        if result.get("status") != "Accepted":
            raise SystemExit(f"Notarization rejected; see {work / 'notarization-log.json'}")
    elif not args.resume_archive:
        # Xcode can use the account already signed in under Settings > Accounts;
        # no password is read, embedded in this script, or passed on the command line.
        archive = work / "SkywaveSDR.xcarchive"
        product = archive / "Products/Applications" / app.name
        product.parent.mkdir(parents=True, exist_ok=True)
        run("/usr/bin/ditto", app, product)
        metadata = dict(
            ArchiveVersion=2, CreationDate=datetime.now(timezone.utc).replace(tzinfo=None),
            Name="Skywave SDR", SchemeName="SkywaveSDR",
            ApplicationProperties=dict(
                ApplicationPath=f"Applications/{app.name}",
                CFBundleIdentifier=info["CFBundleIdentifier"],
                CFBundleShortVersionString=info["CFBundleShortVersionString"],
                CFBundleVersion=info["CFBundleVersion"],
                SigningIdentity=args.identity, Team=args.team))
        (archive / "Info.plist").write_bytes(plistlib.dumps(metadata))
        options = work / "ExportOptions.plist"
        options.write_bytes(plistlib.dumps(export_options(app, info["CFBundleIdentifier"], args.identity, args.team)))
        run("xcodebuild", "-exportArchive", "-archivePath", archive,
            "-exportOptionsPlist", options, "-exportPath", work / "Upload", "-allowProvisioningUpdates")
    if not args.profile:
        archive = args.resume_archive.resolve() if args.resume_archive else work / "SkywaveSDR.xcarchive"
        # Xcode may re-sign nested code during export. Distribute the notarized
        # export, whose signature matches Apple's ticket, rather than the input.
        exported = work / "Notarized"
        export_notarized(archive, exported)
        candidates = []
        for candidate in exported.rglob("*.app"):
            info_path = candidate / "Contents/Info.plist"
            if info_path.is_file() and plistlib.loads(info_path.read_bytes()).get("CFBundleIdentifier") == info["CFBundleIdentifier"]:
                candidates.append(candidate)
        if len(candidates) != 1:
            raise SystemExit(f"Expected one notarized Skywave app in {exported}")
        exported_info = plistlib.loads((candidates[0] / "Contents/Info.plist").read_bytes())
        for key in ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion", "SkywaveSourceCommit"):
            if exported_info.get(key) != info.get(key):
                raise SystemExit(f"Notarized export unexpectedly changed {key}")
        # Replace only the temporary staging copy, never an installed application.
        shutil.rmtree(app)
        run("/usr/bin/ditto", candidates[0], app)
    run("xcrun", "stapler", "staple", app)
    run("xcrun", "stapler", "validate", app)
    run("/usr/sbin/spctl", "--assess", "--type", "execute", "--verbose=2", app)


if __name__ == "__main__":
    main()
