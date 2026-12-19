"""Save a verified Mac release and retain DMGs for the newest two build numbers."""

import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile


BUILD = re.compile(r"([0-9]+\.[0-9]+\.[0-9]+)-build-([1-9][0-9]*)")
IMAGES = {
    "with-ATSC": "Skywave-SDR-M1-RSP2pro-with-ATSC.dmg",
    "without-ATSC": "Skywave-SDR-M2-RTL-SDR-without-ATSC.dmg",
}


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def mounted_images():
    data = subprocess.check_output(["hdiutil", "info", "-plist"])
    return {Path(item["image-path"]).resolve() for item in plistlib.loads(data)["images"]}


def record(folder, name):
    path = folder / name
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"Missing or unsafe record {path}")
    data = json.loads(path.read_text())
    if not isinstance(data, dict):
        raise ValueError(f"Invalid record {path}")
    return data


def check_records(folder, records, images):
    checksums = folder / "SHA256SUMS"
    if checksums.is_symlink() or not checksums.is_file():
        raise ValueError(f"Missing checksums in {folder}")
    expected = {name: sha256(folder / name) for name in records}
    expected.update({p.name: digest for p, digest in images.items()})
    # Compare only known filenames. Never follow paths supplied by a checksum list.
    for line in checksums.read_text().splitlines():
        digest, _, name = line.partition("  ")
        if name in expected and expected[name] != digest:
            raise ValueError(f"Checksum mismatch for {folder / name}")
        expected.pop(name, None)
    if expected:
        raise ValueError(f"Missing checksums in {folder} for {sorted(expected)}")


def verified_images(folder):
    """Require a complete set of receipts. Never use manifest text as a file path."""
    match = BUILD.fullmatch(folder.name)
    if not match or folder.is_symlink() or not folder.is_dir():
        raise ValueError(f"Invalid release folder {folder}")
    version, number = match.groups()
    manifest = record(folder, "release-manifest.json")
    identity = {"version": version, "build": int(number), "sourceCommit": manifest.get("sourceCommit")}
    items = manifest.get("installers")
    if (manifest.get("version") != version or manifest.get("build") != int(number)
            or not identity["sourceCommit"] or manifest.get("status", "verified") != "verified"
            or not (manifest.get("verificationTimeUTC") or manifest.get("verifiedAtUTC"))
            or not isinstance(items, list) or not items):
        raise ValueError(f"Incomplete release manifest in {folder}")
    records = ["RELEASE-NOTES.txt", "source-manifest.json", "release-manifest.json"]
    for name in records:
        path = folder / name
        if path.is_symlink() or not path.is_file() or not path.stat().st_size:
            raise ValueError(f"Missing release record {path}")
    if ("sourceManifestSHA256" in manifest
            and manifest["sourceManifestSHA256"] != sha256(folder / "source-manifest.json")):
        raise ValueError(f"Changed source manifest in {folder}")

    images = {}
    for item in items:
        edition = item.get("edition") if isinstance(item, dict) else None
        if not isinstance(edition, str) or edition not in IMAGES:
            raise ValueError(f"Unknown installer edition in {folder}")
        path = folder / IMAGES[edition]
        receipt_name = f"installer-verification-{edition}.json"
        receipt = record(folder, receipt_name)
        records.append(receipt_name)
        if (path in images or path.is_symlink() or not path.is_file()
                or path.stat().st_nlink != 1 or not path.stat().st_size):
            raise ValueError(f"Missing, repeated or unsafe installer {path}")
        expected = dict(file=path.name, edition=edition, sha256=sha256(path),
                        bytes=path.stat().st_size, dmgSignature="verified",
                        signatureAndNestedCode="verified")
        if any(item.get(k) != v or receipt.get(k) != v for k, v in expected.items()):
            raise ValueError(f"Installer verification mismatch for {path}")
        if any(receipt.get(k) != v for k, v in identity.items()):
            raise ValueError(f"Receipt belongs to another release for {path}")
        for entry in (item, receipt):
            ticket = entry.get("notarization", {})
            if not isinstance(ticket, dict) or (ticket.get("submitted") and
                    (not ticket.get("appStapled") or not ticket.get("appGatekeeperAccepted"))):
                raise ValueError(f"Unfinished notarization for {path}")
        images[path] = expected["sha256"]
    if any((folder / name).exists() and folder / name not in images for name in IMAGES.values()):
        raise ValueError(f"Unverified edition in {folder}")
    check_records(folder, records, images)
    return images


def inventory(folder):
    result = {}
    for path in folder.rglob("*"):
        if path.is_symlink() or not (path.is_dir() or path.is_file()):
            raise ValueError(f"Unsafe release entry {path}")
        if path.is_file():
            result[path.relative_to(folder)] = sha256(path)
    return result


def save_release(source, destination, scratch, dry_run):
    verified_images(source)
    hashes = inventory(source)
    if destination.is_symlink():
        raise ValueError(f"Unsafe destination {destination}")
    if destination.exists():
        existing = inventory(destination)
        if any(existing.get(path) != digest for path, digest in hashes.items()):
            raise ValueError(f"Existing delivery differs. Keeping both copies of {source.name}")
        verified_images(destination)
        return
    if dry_run:
        return
    scratch.mkdir(parents=True, exist_ok=True)
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=scratch, prefix="installer-delivery-") as temp:
        staged = Path(temp) / source.name
        if sys.platform == "darwin":
            subprocess.run(["/usr/bin/ditto", source, staged], check=True)
        else:
            shutil.copytree(source, staged, symlinks=True)
        if inventory(staged) != hashes or inventory(source) != hashes:
            raise ValueError(f"Release changed during copy of {source.name}")
        verified_images(staged)
        staged.rename(destination)


def deliver(checkout, main, name, *, dry_run=False):
    if not BUILD.fullmatch(name):
        raise ValueError(f"Invalid release name {name}")
    main = main.resolve()
    root = main / "Deliverables" / "Installers"
    if root.resolve() != root:
        raise ValueError(f"Unsafe installer directory {root}")
    source = checkout / ".build" / "releases" / name
    destination = root / name
    save_release(source, destination, main / ".build", dry_run)
    print("Preview" if dry_run else "Verified delivery", destination)

    # A one-edition release counts once, just like a two-edition release.
    releases = {}
    folders = list(root.iterdir()) if root.exists() else []
    if dry_run and not destination.exists():
        folders.append(source)
    for folder in folders:
        match = BUILD.fullmatch(folder.name)
        if not match or folder.is_symlink() or not folder.is_dir():
            continue
        if not any((folder / filename).exists() for filename in IMAGES.values()):
            continue  # Historical records remain after the DMGs are gone.
        try:
            images = verified_images(folder)
        except (ValueError, OSError) as error:
            if folder.name == name:
                raise
            print(f"Leaving {folder.name} untouched. {error}", file=sys.stderr)
            continue
        releases.setdefault(int(match[2]), []).append((folder, images))

    newest = sorted(releases, reverse=True)[:2]
    print("Keeping installer builds", *newest)
    if len(releases) <= 2:
        return
    mounted = mounted_images()
    for number in sorted(releases.keys() - set(newest)):
        for folder, images in releases[number]:
            if any(path.resolve() in mounted for path in images):
                print("Deferring mounted build", folder.name)
                continue
            if folder.parent != root and not dry_run:
                raise ValueError(f"Unexpected installer location {folder}")
            if root.resolve() != root or verified_images(folder) != images:
                raise ValueError(f"Changed release {folder}")
            for path in images:
                if not dry_run:
                    path.unlink()
                print("Would remove" if dry_run else "Removed", path.name, "from", folder.name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("release", help="Release folder name, e.g. 0.6.0-build-70")
    parser.add_argument("--dry-run", action="store_true", help="Preview delivery and removal without writing")
    args = parser.parse_args()
    checkout = Path(__file__).resolve().parents[1]
    worktrees = subprocess.check_output(
        ["git", "-C", checkout, "worktree", "list", "--porcelain", "-z"])
    first = worktrees.split(b"\0", 1)[0].decode()
    if not first.startswith("worktree "):
        raise SystemExit("Could not locate the main checkout")
    deliver(checkout, Path(first[len("worktree "):]), args.release, dry_run=args.dry_run)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError, plistlib.InvalidFileException) as error:
        raise SystemExit(f"Installer delivery or retention stopped. {error}") from error
