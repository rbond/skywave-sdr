"""Retire only inactive, project-owned Xcode Debug app bundles."""

from datetime import datetime, timezone
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import time


PRODUCTS = {
    "macosx": "SkywaveSDR",
    "iphoneos": "SkywaveRemote",
    "iphonesimulator": "SkywaveRemote",
    "appletvos": "SkywaveTV",
    "appletvsimulator": "SkywaveTV",
}
PROTECTED = re.compile(r"archive|baseline|cache|deliverables|installer|notari[sz]|package|"
                       r"release|runtime|testflight|tools|\.app$", re.I)


def derived_roots(main):
    # A few Debug products supply assets or frameworks to tests. Keep them
    # until the corresponding path is no longer referenced in the checkout.
    refs = subprocess.run(
        ["git", "grep", "-IhF", ".build/", "--", "Tools", "Tests", "docs"],
        cwd=main, stdout=subprocess.PIPE)
    if refs.returncode not in (0, 1):
        raise ValueError("Cannot check test dependencies")
    references = os.fsdecode(refs.stdout)
    scratch = main / ".build"
    tracked = subprocess.check_output(["git", "ls-files", "-z", "--", ".build"], cwd=main)
    if scratch.is_dir() and scratch.resolve() == scratch and not tracked:
        # Support e.g. .build/task/Derived without descending into other
        # worktrees, build outputs, caches, or component source trees.
        pending = [scratch]
        while pending:
            parent = pending.pop()
            for root in sorted(parent.iterdir()):
                if (root.name.startswith(".") or PROTECTED.search(root.name)
                        or root.is_symlink() or not root.is_dir() or (root / ".git").exists()):
                    continue
                if (root / "Build/Products").is_dir():
                    pattern = re.escape(str(root.relative_to(main))) + r"(?![\w.-])"
                    if not re.search(pattern, references):
                        yield root
                elif len(root.relative_to(scratch).parts) < 3:
                    pending.append(root)
    cache = Path.home() / "Library/Developer/Xcode/DerivedData"
    for root in sorted(cache.glob("SkywaveSDR-*")):
        if root.resolve() == root and root.is_dir():
            yield root


def read_info(path):
    if path.resolve(strict=True) != path or not path.is_file():
        raise ValueError(f"Unsafe plist {path}")
    info = plistlib.loads(path.read_bytes())
    if not isinstance(info, dict):
        raise ValueError(f"Invalid plist {path}")
    return info


def inactive(main, root, app, platform, cutoff):
    if os.path.lexists(root / ".keep") or app.resolve(strict=True) != app:
        return False
    info = root / "info.plist"
    metadata = read_info(info)
    accessed = metadata.get("LastAccessedDate")
    if (metadata.get("WorkspacePath") != str(main / "SkywaveSDR.xcodeproj")
            or not isinstance(accessed, datetime)
            or accessed.replace(tzinfo=timezone.utc).timestamp() >= cutoff
            or info.stat().st_mtime >= cutoff):
        return False
    bundle = app / "Contents" if platform == "macosx" else app
    binary = bundle / "MacOS" / app.stem if platform == "macosx" else bundle / app.stem
    identity = "com.skywave.sdr" if platform == "macosx" else "com.skywave.sdr.remote"
    properties = read_info(bundle / "Info.plist")
    if (properties.get("CFBundleIdentifier") != identity
            or properties.get("CFBundleExecutable") != app.stem
            or properties.get("DTPlatformName") != platform
            or properties.get("CFBundlePackageType") != "APPL"
            or not binary.is_file() or not os.access(binary, os.X_OK)):
        return False
    # Check all members, including hidden ones, without following links or
    # ignoring access errors. A recent launch or rebuild must postpone cleanup.
    pending = [app]
    device = root.stat().st_dev
    while pending:
        path = pending.pop()
        s = path.lstat()
        if (max(s.st_mtime, s.st_ctime) >= cutoff or s.st_dev != device
                or s.st_uid != os.getuid() or path.name in (".git", ".keep")):
            return False
        if stat.S_ISDIR(s.st_mode):
            pending.extend(path.iterdir())
        elif not stat.S_ISREG(s.st_mode) or s.st_nlink != 1:
            return False
    return True


def retire_xcode_apps(main: Path, *, dry_run: bool, in_use):
    cutoff = time.time() - 7 * 86400
    links = subprocess.check_output(
        ["find", ".", "-name", ".git", "-prune", "-o", "-type", "l", "-print0"], cwd=main)
    targets = {(main / os.fsdecode(link)).resolve() for link in links.split(b"\0") if link}
    for root in derived_roots(main):
        for platform, name in PRODUCTS.items():
            config = "Debug" if platform == "macosx" else f"Debug-{platform}"
            app = root / "Build/Products" / config / f"{name}.app"
            if not app.is_dir() or any(p.is_relative_to(app) for p in targets):
                continue
            try:
                if not inactive(main, root, app, platform, cutoff):
                    continue
            except (OSError, ValueError, plistlib.InvalidFileException) as error:
                print("Keeping unverified Xcode product", app, error)
                continue
            if in_use(root):
                print("Keeping active Xcode product", app)
                continue
            if not dry_run:
                if not inactive(main, root, app, platform, cutoff):
                    raise ValueError(f"Xcode product changed during cleanup: {app}")
                shutil.rmtree(app)
            print("Would remove" if dry_run else "Removed", "inactive Xcode product", app)
