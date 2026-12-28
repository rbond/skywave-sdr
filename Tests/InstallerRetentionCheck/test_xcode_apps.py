"""Exercise the Xcode cleanup only inside a scratch repository and home."""
from datetime import datetime, timezone
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools"))
import retire_xcode_apps as retirement


class XcodeAppTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.main = self.home / "checkout"
        self.build = self.main / ".build"
        self.cache = self.home / "Library/Developer/Xcode/DerivedData"
        self.project = self.main / "SkywaveSDR.xcodeproj"
        self.project.mkdir(parents=True)
        self.git("init", "-q")
        (self.main / "Tests").mkdir()
        (self.main / "Tests/run.sh").write_text("derived=.build/used\n")
        self.git("add", "Tests")
        self.now = time.time() + 8 * 86400

    def git(self, *args):
        subprocess.run(["git", *args], cwd=self.main, check=True, capture_output=True)

    def make(self, root, *, config="Debug", project=None, accessed=0, name="SkywaveSDR"):
        app = root / "Build/Products" / config / f"{name}.app"
        contents = app / "Contents" if config == "Debug" else app
        binary = contents / "MacOS" / name if config == "Debug" else app / name
        binary.parent.mkdir(parents=True)
        binary.write_bytes(b"test")
        binary.chmod(0o755)
        (root / "info.plist").write_bytes(plistlib.dumps(dict(
            WorkspacePath=str(project or self.project),
            LastAccessedDate=datetime.fromtimestamp(accessed, timezone.utc).replace(tzinfo=None))))
        (contents / "Info.plist").write_bytes(plistlib.dumps(dict(
            CFBundleIdentifier="com.skywave.sdr" if config == "Debug" else "com.skywave.sdr.remote",
            CFBundleExecutable=name, CFBundlePackageType="APPL",
            DTPlatformName="macosx" if config == "Debug" else config.split("-")[-1])))
        return app

    def run_policy(self, dry_run=False, in_use=lambda root: False):
        with patch.object(Path, "home", return_value=self.home), \
                patch.object(retirement.time, "time", return_value=self.now):
            retirement.retire_xcode_apps(self.main, dry_run=dry_run, in_use=in_use)

    def test_preview_then_only_stale_generated_bundles_are_removed(self):
        apps = [self.make(self.build / "task/Derived"),
                self.make(self.build / "phone", config="Debug-iphoneos", name="SkywaveRemote"),
                self.make(self.cache / "SkywaveSDR-test", config="Debug-appletvos", name="SkywaveTV")]
        for app in apps:
            (app.parent / "keep").touch()
        self.run_policy(dry_run=True)
        self.assertTrue(all(app.exists() for app in apps))
        self.run_policy()
        self.run_policy()
        for app in apps:
            self.assertFalse(app.exists())
            self.assertTrue((app.parent / "keep").exists())

    def test_open_pinned_changed_and_recent(self):
        active = self.build / "open"
        recent = self.make(self.build / "latest")
        os.utime(recent / "Contents/Info.plist", (self.now, self.now))
        apps = [self.make(active), self.make(self.build / "pinned"), recent,
                self.make(self.cache / "SkywaveSDR-test", accessed=self.now)]
        (self.build / "pinned/.keep").touch()
        self.run_policy(in_use=lambda root: root == active)
        self.assertTrue(all(app.exists() for app in apps))

    def test_out_of_scope_and_unsafe_paths(self):
        apps = [self.make(self.build / name) for name in
                ("linked", "used", "worktree/t", "baseline", "releases/old",
                 "testflight", "tools", "unverified", "symlink", "hardlink")]
        apps += [self.make(self.cache / "SkywaveSDR-test", project="other"),
                 self.make(self.build / "releasecheck", config="Release"),
                 self.make(self.build / "other", name="Unrelated"),
                 self.make(self.main / "Deliverables/a")]
        (self.main / "dependency").symlink_to(apps[0] / "Contents")
        (self.build / "worktree/.git").touch()
        (self.build / "unverified/info.plist").unlink()
        (apps[8] / "link").symlink_to(self.home)
        os.link(apps[9] / "Contents/Info.plist", self.home / "alias")
        self.run_policy()
        self.assertTrue(all(app.exists() for app in apps))

    def test_tracked_and_modified_during_open_file_check(self):
        app = self.make(self.build / "referenced")
        self.git("add", "-f", str(app))
        self.run_policy()
        self.assertTrue(app.exists())
        self.git("rm", "-r", "--cached", "-f", str(app))

        def changed(root):
            (root / ".keep").touch()
            return False

        with self.assertRaises(ValueError):
            self.run_policy(in_use=changed)
        self.assertTrue(app.exists())


if __name__ == "__main__":
    unittest.main()
