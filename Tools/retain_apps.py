"""Preview or apply Skywave's local application retention policy on macOS."""

import argparse
from collections import defaultdict
import fcntl
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile

from retire_xcode_apps import retire_xcode_apps


LOCATIONS = {
    "Baselines": "SkywaveSDR.app",
    "Baselines/Studio": "Skywave Studio.app",
    "Studio": "Skywave Studio.app",
}
ERRORS = (OSError, ValueError, subprocess.CalledProcessError, plistlib.InvalidFileException)


def main_checkout(checkout):
    worktrees = subprocess.check_output(
        ["git", "-C", checkout, "worktree", "list", "--porcelain", "-z"])
    first = worktrees.split(b"\0", 1)[0].decode()
    if not first.startswith("worktree "):
        raise ValueError("Could not locate the main checkout")
    return Path(first[len("worktree "):]).resolve(strict=True)


def open_paths():
    """Fail closed when macOS process inspection is unavailable."""
    processes = subprocess.check_output(["/bin/ps", "-A", "-o", "comm="], text=True)
    builders = {"xcodebuild", "xctest", "swift-frontend", "clang", "notarytool", "codesign"}
    if any(Path(name.strip()).name in builders for name in processes.splitlines()):
        raise ValueError("Build, test or signing job in progress. Retry when idle.")
    output = subprocess.check_output(
        ["/usr/sbin/lsof", "-nP", "-Fn", "-u", str(os.getuid())])
    paths = {Path(os.fsdecode(line[1:])) for line in output.splitlines() if line.startswith(b"n/")}
    if Path.cwd() not in paths:
        raise ValueError("Cannot confirm open files. Retaining local apps.")
    return paths


def in_use(root):
    return any(path.is_relative_to(root) for path in open_paths())


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def inventory(root):
    """Compare contents, modes and empty folders. Never follow links in checkpoints."""
    if root.resolve(strict=True) != root or not root.is_dir():
        raise ValueError(f"Unsafe folder {root}")
    device = root.stat().st_dev
    result = {}

    def visit(path):
        info = path.lstat()
        mode = info.st_mode
        if info.st_dev != device or path.name in (".git", ".keep"):
            raise ValueError(f"Protected path {path}")
        if stat.S_ISDIR(mode):
            result[path.relative_to(root)] = (mode, None)
            for child in path.iterdir():
                visit(child)
        elif stat.S_ISREG(mode) and info.st_nlink == 1:
            result[path.relative_to(root)] = (mode, digest(path))
        else:
            raise ValueError(f"Linked or special entry {path}")

    visit(root)
    return result


def verify_app(app):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if (not isinstance(info, dict) or info.get("CFBundleIdentifier") != "com.skywave.sdr"
            or info.get("CFBundleExecutable") != "SkywaveSDR"
            or not os.access(app / "Contents/MacOS/SkywaveSDR", os.X_OK)):
        raise ValueError(f"Unexpected application {app}")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)


def checkpoint(app):
    folder = app.parent
    files = inventory(folder)
    if {p for p in files if p.suffix == ".app"} != {Path(app.name)}:
        raise ValueError("Expected a single standalone application")
    if any(p.suffix in {".xcarchive", ".ipa", ".dmg"} for p in files):
        raise ValueError("Mixed release and comparison files")
    # Look up the paths in the inventory, never open a path provided by a manifest.
    sums = folder / "SHA256SUMS"
    if sums.exists():
        for line in sums.read_text().splitlines():
            expected, separator, name = line.partition("  ")
            if not separator or files.get(Path(name), (None, None))[1] != expected:
                raise ValueError(f"Checkpoint checksum mismatch for {name}")
    verify_app(app)
    return files


def archive(app, original, destination, scratch):
    """Publish a verified recovery copy before moving only the loose application."""
    folder = app.parent
    if (destination.resolve() != destination or destination.exists()
            or scratch.resolve() != scratch or folder.resolve() != folder):
        raise ValueError(f"Conflicting archive or unsafe path for {folder}")
    scratch.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=scratch, prefix="verify-baseline-") as temp:
        stage = Path(temp) / "archive"
        stage.mkdir()
        zip_path = stage / "Checkpoint.zip"
        restored = Path(temp) / "restore"
        subprocess.run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent",
                        folder, zip_path], check=True)
        checksum = digest(zip_path)
        subprocess.run(["/usr/bin/ditto", "-x", "-k", zip_path, restored], check=True)
        if checkpoint(restored / folder.name / app.name) != original:
            raise ValueError("Restored checkpoint differs from the original")
        (stage / "SHA256SUMS").write_text(f"{checksum}  Checkpoint.zip\n")
        destination.parent.mkdir(parents=True, exist_ok=True)
        if destination.resolve() != destination or destination.exists():
            raise ValueError(f"Archive conflict at {destination}")
        stage.rename(destination)

    if (digest(destination / "Checkpoint.zip") != checksum or inventory(folder) != original
            or in_use(folder)):
        raise ValueError(f"Changed or busy checkpoint. Original retained alongside {destination}")

    # Isolate the app and recheck it before removal. Never let automatic temp cleanup
    # discard the original if it changed between verification and the rename.
    hold = Path(tempfile.mkdtemp(dir=scratch, prefix="retiring-baseline-"))
    moved = hold / app.name
    try:
        app.rename(moved)
        try:
            expected = {p.relative_to(app.name): v for p, v in original.items()
                        if p.is_relative_to(app.name)}
            if inventory(moved) != expected or os.path.lexists(folder / ".keep"):
                raise ValueError(f"Application changed during retirement of {app}")
        except BaseException:
            if not os.path.lexists(app):
                moved.rename(app)
            raise
        shutil.rmtree(moved)
    finally:
        if not os.path.lexists(moved):
            hold.rmdir()
        else:
            print(f"Check retained files at {moved}", file=sys.stderr)


def retain_baselines(main, *, dry_run):
    delivery = main / "Deliverables"
    active = open_paths()
    groups = defaultdict(list)
    for location, name in LOCATIONS.items():
        root = delivery / location
        if root.resolve() != root:
            raise ValueError(f"Unsafe baseline folder {root}")
        if not root.exists():
            continue
        for folder in sorted(root.iterdir()):
            if (folder.is_symlink() or not folder.is_dir() or folder.name.startswith((".", "pre-"))
                    or folder.suffix in {".app", ".xcarchive"}):
                continue
            app = folder / name
            if not os.path.lexists(app):
                continue
            if os.path.lexists(folder / ".keep") or any(p.is_relative_to(folder) for p in active):
                print("Keeping pinned or active checkpoint", folder)
                continue
            try:
                files = checkpoint(app)
                info = folder.stat()
                # ditto can preserve the old app's date across many different builds.
                created = getattr(info, "st_birthtime", info.st_mtime)
                groups[name].append((created, app, files))
            except ERRORS as error:
                print(f"Keeping unverified checkpoint {folder}. {error}", file=sys.stderr)

    for name, verified in groups.items():
        ordered = sorted(verified, reverse=True)
        for _, app, _ in ordered[:2]:
            print("Keeping recent checkpoint", app)
        for _, app, files in ordered[2:]:
            relative = app.parent.relative_to(delivery)
            destination = delivery / "Baseline Archives" / relative
            if destination.resolve() != destination or destination.exists():
                print("Keeping original due to archive conflict", app, file=sys.stderr)
                continue
            if dry_run:
                print("Would archive checkpoint and retire", app)
            else:
                archive(app, files, destination, main / ".build")
                print("Archived, restored, verified and retired", app, flush=True)


def retain_apps(main, *, dry_run):
    if sys.platform != "darwin":
        raise ValueError("Application retention requires macOS")
    lock = os.open(main, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if subprocess.check_output(["git", "-C", main, "ls-files", "-z", "--",
                                    "Deliverables/Baselines", "Deliverables/Studio",
                                    "Deliverables/Baseline Archives", ".build"]):
            raise ValueError("Tracked files found in local retention folders")
        retain_baselines(main, dry_run=dry_run)
        retire_xcode_apps(main, dry_run=dry_run, in_use=in_use)
    finally:
        os.close(lock)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--apply", action="store_true", help="Archive and retire eligible applications")
    mode.add_argument("--dry-run", action="store_true", help="Preview only (default)")
    args = parser.parse_args()
    try:
        retain_apps(main_checkout(Path(__file__).resolve().parents[1]), dry_run=not args.apply)
    except ERRORS as error:
        raise SystemExit(f"Application retention stopped. {error}") from error
