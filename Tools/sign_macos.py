#!/usr/bin/env python3
"""Sign bundled native code from the inside out; never use codesign --deep to sign."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import plistlib
import struct
import subprocess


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
            command += ["--entitlements", str(args.entitlements)]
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
                if bool(actual.get(key)) != bool(expected.get(key)):
                    raise RuntimeError(f"Unexpected or missing entitlement {key}: {path}")

    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(verify, files + [(app, True)]))
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", str(app))
    print(f"Verified Developer ID signatures: {len(files)} native files, {len(bundles)} nested bundles; Hardened Runtime on all executables.", flush=True)


if __name__ == "__main__":
    main()
