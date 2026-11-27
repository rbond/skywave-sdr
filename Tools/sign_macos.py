#!/usr/bin/env python3
"""Sign bundled native code from the inside out; never use codesign --deep to sign."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import tempfile


def weather_profile(app, team, identifier, explicit=None):
    """Use a Developer ID profile, never a machine-limited development profile."""
    embedded = app / "Contents/embedded.provisionprofile"
    candidates = [explicit] if explicit else [embedded]
    if not explicit:
        for directory in (Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles",
                          Path.home() / "Library/MobileDevice/Provisioning Profiles"):
            candidates.extend(directory.glob("*.provisionprofile"))
    matches = []
    for path in candidates:
        if not path or not path.is_file():
            continue
        result = subprocess.run(["/usr/bin/security", "cms", "-D", "-i", str(path)], capture_output=True)
        if result.returncode:
            continue
        try:
            profile = plistlib.loads(result.stdout)
            grants = profile["Entitlements"]
            expiration = profile["ExpirationDate"].replace(tzinfo=timezone.utc)
            if (profile.get("ProvisionsAllDevices") is True and not profile.get("ProvisionedDevices") and
                    team in profile.get("TeamIdentifier", []) and expiration > datetime.now(timezone.utc) and
                    grants.get("com.apple.application-identifier") == f"{team}.{identifier}" and
                    grants.get("com.apple.developer.team-identifier") == team and
                    grants.get("com.apple.developer.weatherkit") is True and not grants.get("get-task-allow") and
                    not grants.get("com.apple.security.get-task-allow")):
                matches.append((expiration, path))
        except (ValueError, KeyError, TypeError):
            continue
    if not matches:
        raise SystemExit("WeatherKit requires an unexpired Developer ID provisioning profile for this app/team. "
                         "Export a WeatherKit-enabled Mac archive using Xcode’s Developer ID distribution "
                         "with automatic signing, or supply --provisioning-profile. A development profile cannot be distributed.")
    return max(matches, key=lambda item: item[0])[1]


def executable(path):
    """Return None for resources, or whether any Mach-O slice is MH_EXECUTE."""
    with path.open("rb") as stream:
        header = stream.read(32)
        magic = header[:4]
        if magic in (b"\xce\xfa\xed\xfe", b"\xcf\xfa\xed\xfe"):
            return struct.unpack_from("<I", header, 12)[0] == 2
        if magic in (b"\xfe\xed\xfa\xce", b"\xfe\xed\xfa\xcf"):
            return struct.unpack_from(">I", header, 12)[0] == 2
        if magic not in (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"):
            return None
        count = struct.unpack_from(">I", header, 4)[0]
        # Java class files share FAT_MAGIC. A real universal Mach-O has few slices.
        if count > 32:
            return None
        stride = 32 if magic[-1] == 0xbf else 20
        stream.seek(8)
        table = stream.read(count * stride)
        results = []
        for index in range(count):
            offset = struct.unpack_from(">Q" if stride == 32 else ">I", table, index * stride + 8)[0]
            stream.seek(offset)
            item = stream.read(16)
            if item[:4] not in (b"\xce\xfa\xed\xfe", b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xce", b"\xfe\xed\xfa\xcf"):
                return None
            results.append(struct.unpack_from("<I" if item[0] in (0xce, 0xcf) else ">I", item, 12)[0] == 2)
        return any(results)


def run(*args):
    result = subprocess.run(args, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if result.returncode:
        raise RuntimeError(f"{' '.join(map(str, args))}\n{result.stdout}")
    return result.stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--identity", required=True)
    parser.add_argument("--team", required=True)
    parser.add_argument("--entitlements", required=True, type=Path)
    parser.add_argument("--provisioning-profile", type=Path, help="Developer ID profile authorizing WeatherKit")
    parser.add_argument("--verify-only", action="store_true")
    args = parser.parse_args()
    app = args.app.resolve(strict=True)
    app_info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    main_executable = app / "Contents/MacOS" / app_info["CFBundleExecutable"]
    decoder_entitlements = Path(__file__).resolve().parent.parent / "Config/WSJTXDecoder.entitlements"
    jt9 = app / "Contents/Resources/DecoderTools/wsjt-x/jt9-arm64/bin/jt9"
    entitlements = plistlib.loads(args.entitlements.read_bytes())
    if entitlements.get("com.apple.security.get-task-allow"):
        raise SystemExit("Distribution entitlements must not allow debugging.")
    if entitlements.get("com.apple.developer.weatherkit"):
        # WeatherKit is a restricted entitlement. Both its Apple-issued profile
        # and application/team identifiers must survive our inside-out signing.
        embedded = app / "Contents/embedded.provisionprofile"
        profile = weather_profile(app, args.team, app_info["CFBundleIdentifier"],
                                  embedded if args.verify_only else args.provisioning_profile)
        if not args.verify_only and profile.resolve() != embedded.resolve():
            shutil.copyfile(profile, embedded)
        entitlements["com.apple.application-identifier"] = f"{args.team}.{app_info['CFBundleIdentifier']}"
        entitlements["com.apple.developer.team-identifier"] = args.team
    effective_entitlements = tempfile.TemporaryDirectory(prefix="skywave-signing-")
    entitlement_file = Path(effective_entitlements.name) / "release.plist"
    entitlement_file.write_bytes(plistlib.dumps(entitlements))
    files = []
    bundles = []
    for path in app.rglob("*"):
        if path.is_symlink():
            if not path.resolve().is_relative_to(app):
                raise SystemExit(f"External bundle symlink: {path}")
            continue
        if path.is_file():
            kind = executable(path)
            if kind is not None:
                files.append((path, kind))
        elif path.suffix in (".app", ".framework", ".xpc", ".appex", ".bundle"):
            # Resource-only bundles don't need a code signature.
            info = path / "Contents/Info.plist"
            if not info.is_file():
                info = path / "Resources/Info.plist"
            if info.is_file() and plistlib.loads(info.read_bytes()).get("CFBundleExecutable"):
                bundles.append(path)

    def sign(item):
        path, is_executable = item
        command = ["/usr/bin/codesign", "--force", "--sign", args.identity, "--timestamp"]
        if is_executable:
            command += ["--options", "runtime"]
        if path == app:
            command += ["--entitlements", str(entitlement_file)]
        elif path == jt9:
            command += ["--entitlements", str(decoder_entitlements)]
        run(*command, str(path))

    if not args.verify_only:
        bundle_executables = set()
        for bundle in bundles + [app]:
            info = bundle / "Contents/Info.plist"
            if not info.is_file():
                info = bundle / "Resources/Info.plist"
            name = plistlib.loads(info.read_bytes())["CFBundleExecutable"]
            candidates = [bundle / "Contents/MacOS" / name, bundle / name]
            bundle_executables.add(next(path.resolve() for path in candidates if path.is_file()))
        # Leaf signatures are independent. Bundle resource seals must follow them.
        # Signing a bundle's main executable by path can also update its resource
        # seal, so sign those executables only through their bundle, after leaves.
        with ThreadPoolExecutor(max_workers=4) as pool:
            list(pool.map(sign, [item for item in files if item[0] not in bundle_executables]))
        for path in sorted(bundles, key=lambda path: len(path.parts), reverse=True):
            sign((path, True))
        sign((app, True))

    def verify(item):
        path, is_executable = item
        run("/usr/bin/codesign", "--verify", "--strict", str(path))
        info = run("/usr/bin/codesign", "--display", "--verbose=4", str(path))
        if f"TeamIdentifier={args.team}" not in info or "Timestamp=" not in info:
            raise RuntimeError(f"Missing distribution team or secure timestamp: {path}\n{info}")
        if is_executable and "(runtime)" not in info:
            raise RuntimeError(f"Missing Hardened Runtime: {path}")
        if is_executable:
            data = run("/usr/bin/codesign", "--display", "--entitlements", ":-", str(path))
            xml_start = data.find("<?xml")
            actual = plistlib.loads(data[xml_start:].encode()) if xml_start >= 0 else {}
            if actual.get("com.apple.security.get-task-allow"):
                raise RuntimeError(f"Debug entitlement in distribution: {path}")
            expected = entitlements if path in (app, main_executable) else (
                plistlib.loads(decoder_entitlements.read_bytes()) if path == jt9 else {})
            exceptions = set(key for key in actual if key.startswith("com.apple.security.cs."))
            for key in exceptions | set(expected):
                if actual.get(key) != expected.get(key):
                    raise RuntimeError(f"Unexpected or missing entitlement {key}: {path}")

    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(verify, files + [(app, True)]))
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", str(app))
    if entitlements.get("com.apple.developer.weatherkit"):
        profile = plistlib.loads(subprocess.run(
            ["/usr/bin/security", "cms", "-D", "-i", str(app / "Contents/embedded.provisionprofile")],
            check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout)
        certificate_prefix = Path(effective_entitlements.name) / "signer-"
        run("/usr/bin/codesign", "--display", f"--extract-certificates={certificate_prefix}", str(app))
        certificate = Path(str(certificate_prefix) + "0").read_bytes()
        if certificate not in profile.get("DeveloperCertificates", []):
            raise RuntimeError("The embedded WeatherKit profile does not authorize this app’s signing certificate.")
    print(f"Verified Developer ID signatures: {len(files)} native files, {len(bundles)} nested bundles; Hardened Runtime on all executables.", flush=True)


if __name__ == "__main__":
    main()
