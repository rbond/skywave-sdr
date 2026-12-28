"""Exercise the real Mac ZIP round trip on disposable checkpoints only."""

import contextlib
import io
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools"))
import retain_apps as policy


class BaselineTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.main = Path(temp.name).resolve()
        self.delivery = self.main / "Deliverables"
        self.saved = self.delivery / "Baseline Archives"
        self.active = set()
        self.enterContext(patch.object(policy, "open_paths", return_value=self.active))
        self.verify = self.enterContext(patch.object(policy, "verify_app"))
        self.enterContext(contextlib.redirect_stdout(io.StringIO()))

    def make(self, key, location="Baselines"):
        folder = self.delivery / location / key
        app = folder / policy.LOCATIONS[location]
        app.mkdir(parents=True)
        binary = app / "test"
        binary.write_bytes(b"executable")
        binary.chmod(0o755)
        (folder / "SHA256SUMS").write_text(f"{policy.digest(binary)}  {app.name}/test\n")
        (folder / "Notes.txt").write_text(key)
        return app

    def run_policy(self, dry_run=False):
        policy.retain_baselines(self.main, dry_run=dry_run)

    def test_dry_run_combines_studio_locations_and_excludes_reserved_copies(self):
        old = self.make("0")
        studio = self.make("0", "Studio")
        for i in ("1", "2"):
            self.make(i)
            self.make(i, "Baselines/Studio")
        self.make("pre-studio")
        self.make("pre-radtel-2026-11-30")
        self.make("pinned").parent.joinpath(".keep").touch()
        self.active.add(self.make("busy") / "test")
        (self.delivery / "Baselines/other").symlink_to(old.parent)
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            self.run_policy(dry_run=True)
        planned = [line for line in output.getvalue().splitlines() if line.startswith("Would")]
        self.assertEqual(2, len(planned))
        for app in old, studio:
            self.assertTrue(any(line.endswith(str(app)) for line in planned))
            self.assertTrue(app.exists())
        self.assertFalse(self.saved.exists())
        self.assertFalse((self.main / ".build").exists())

    def test_unverified_or_mixed_checkpoints_do_not_displace_verified_copies(self):
        older = self.make("0")
        self.make("1")
        self.make("2").joinpath("test").write_bytes(b"changed")
        self.make("3").joinpath("link").symlink_to(older)
        self.make("4").parent.joinpath("Release.xcarchive").mkdir()
        self.make("5").parent.joinpath("SHA256SUMS").write_text("invalid  ../../other\n")
        self.make("6").parent.joinpath("New.app").mkdir()
        self.run_policy()
        self.assertTrue(older.is_dir())
        self.assertFalse(self.saved.exists())

    def test_failed_process_inspection_does_not_start_cleanup(self):
        app = self.make("0")
        self.make("1")
        self.make("2")
        with patch.object(policy, "open_paths", side_effect=OSError("no open file list")):
            with self.assertRaises(OSError):
                self.run_policy()
        self.assertTrue(app.is_dir())
        self.assertFalse(self.saved.exists())

    @unittest.skipUnless(sys.platform == "darwin", "macOS ditto")
    def test_verified_zip_and_idempotent_retirement(self):
        old = self.make("0 - Old")
        original = policy.inventory(old.parent)
        keep = [self.make(i) for i in ("1", "2")]
        self.run_policy()
        self.run_policy()
        self.assertFalse(old.exists())
        self.assertTrue(all(p.is_dir() for p in keep))
        self.assertTrue((old.parent / "Notes.txt").is_file())
        backup = self.saved / "Baselines" / old.parent.name
        archive = backup / "Checkpoint.zip"
        self.assertEqual((backup / "SHA256SUMS").read_text(), f"{policy.digest(archive)}  Checkpoint.zip\n")
        restore = self.main / "restore"
        subprocess.run(["/usr/bin/ditto", "-x", "-k", archive, restore], check=True)
        self.assertEqual(policy.inventory(restore / old.parent.name), original)
        self.assertTrue(any("restore" in p.args[0].parts for p in self.verify.call_args_list))

    @unittest.skipUnless(sys.platform == "darwin", "macOS ditto")
    def test_damaged_zip_or_failed_signature_never_retires_original(self):
        old = self.make("0")
        self.make("1")
        self.make("2")
        run = subprocess.run

        def corrupt(args, **kwargs):
            if "-x" in args:
                args[-2].write_bytes(b"broken")
            return run(args, **kwargs)

        with patch.object(subprocess, "run", side_effect=corrupt):
            with self.assertRaises(subprocess.CalledProcessError):
                self.run_policy()
        self.verify.side_effect = self.fail_if_restored
        with self.assertRaisesRegex(ValueError, "bad signature"):
            self.run_policy()
        self.assertTrue(old.is_dir())
        self.assertFalse(self.saved.exists())

    @staticmethod
    def fail_if_restored(path):
        if "restore" in path.parts:
            raise ValueError("bad signature")

    @unittest.skipUnless(sys.platform == "darwin", "macOS ditto")
    def test_changed_source_and_existing_archive_retained(self):
        app = self.make("0")
        self.make("1")
        self.make("2")

        def change_during_restore(path):
            if "restore" in path.parts:
                (app / "test").write_bytes(b"new build")

        self.verify.side_effect = change_during_restore
        with self.assertRaisesRegex(ValueError, "Changed or busy"):
            self.run_policy()
        self.assertEqual((app / "test").read_bytes(), b"new build")
        (app / "test").write_bytes(b"executable")
        self.run_policy()
        self.assertTrue(app.is_dir())

    @unittest.skipUnless(sys.platform == "darwin", "macOS ditto")
    def test_last_moment_change_restores_original_to_its_folder(self):
        app = self.make("0")
        self.make("1")
        self.make("2")
        original = policy.inventory

        def changed(folder):
            if folder.parent.name.startswith("retiring-baseline-"):
                (folder / "new file").write_bytes(b"late change")
            return original(folder)

        with patch.object(policy, "inventory", side_effect=changed):
            with self.assertRaisesRegex(ValueError, "changed during retirement"):
                self.run_policy()
        self.assertEqual((app / "new file").read_bytes(), b"late change")
        self.assertTrue((app / "test").is_file())

    def test_archive_location_symlink_is_not_followed(self):
        app = self.make("0")
        self.make("1")
        self.make("2")
        outside = self.main / "other"
        outside.mkdir()
        self.saved.symlink_to(outside)
        self.run_policy()
        self.assertTrue(app.is_dir())
        self.assertEqual(list(outside.iterdir()), [])
