"""Exercise installer delivery and retention using only temporary files."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools"))
import deliver_installers as delivery


M1 = "Skywave-SDR-M1-RSP2pro-with-ATSC.dmg"
M2 = "Skywave-SDR-M2-RTL-SDR-without-ATSC.dmg"
EDITIONS = {M1: "with-ATSC", M2: "without-ATSC"}
WHEN = "2026-12-18T18:00:00+00:00"
ERRORS = (ValueError, RuntimeError, OSError)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def release(parent, number, files=(M1, M2), *, verified=True):
    folder = parent / f"0.6.0-build-{number}"
    folder.mkdir(parents=True)
    identity = dict(version="0.6.0", build=number, sourceCommit=f"{number:040x}")
    (folder / "RELEASE-NOTES.txt").write_text(f"Build {number}\n")
    source = folder / "source-manifest.json"
    source.write_text(json.dumps(identity))
    installers = []
    for filename in files:
        image = folder / filename
        image.write_bytes(f"{number}/{filename}".encode())
        edition = EDITIONS[filename]
        item = dict(file=filename, edition=edition, bytes=image.stat().st_size,
                    sha256=digest(image), dmgSignature="verified" if verified else "failed",
                    signatureAndNestedCode="verified")
        installers.append(item)
        receipt = dict(**identity, **item, verifiedAtUTC=WHEN, notarized=filename == M2)
        (folder / f"installer-verification-{edition}.json").write_text(json.dumps(receipt))
    manifest = dict(**identity, installers=installers, verificationTimeUTC=WHEN,
                    sourceManifestSHA256=digest(source))
    (folder / "release-manifest.json").write_text(json.dumps(manifest))
    checksums = "".join(f"{digest(p)}  {p.name}\n" for p in sorted(folder.iterdir()))
    (folder / "SHA256SUMS").write_text(checksums)
    return folder


class InstallerRetentionTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name).resolve()
        self.checkout, self.main = root / "worktree", root / "main"
        self.history = self.main / "Deliverables/Installers"
        self.old = release(self.history, 98)
        self.previous = release(self.history, 99, (M2,))
        self.current = release(self.checkout / ".build/releases", 100, (M2,))
        self.target = self.history / self.current.name
        self.mounts = set()
        mounts = patch.object(delivery, "mounted_images", return_value=self.mounts)
        mounts.start()
        self.addCleanup(mounts.stop)

    def deliver(self, **kwargs):
        delivery.deliver(self.checkout, self.main, self.current.name, **kwargs)

    def test_two_builds_overall_preserve_all_records(self):
        (self.old / "unknown.dat").write_bytes(b"retain")
        (self.old / "evidence").mkdir()
        (self.old / "evidence" / M1).write_bytes(b"unrelated")
        records = {p: p.read_bytes() for p in self.old.rglob("*")
                   if p.is_file() and p not in (self.old / M1, self.old / M2)}
        self.deliver()
        for filename in (M1, M2):
            self.assertFalse((self.old / filename).exists())
        for path, data in records.items():
            self.assertEqual(path.read_bytes(), data)
        self.assertTrue((self.previous / M2).is_file())
        for path in self.current.iterdir():
            self.assertEqual((self.target / path.name).read_bytes(), path.read_bytes())

    def test_mounted_changed_and_unverified_images_survive(self):
        bad = release(self.history, 96, (M2,), verified=False) / M2
        changed = release(self.history, 97, (M1,)) / M1
        changed.write_bytes(b"X" * changed.stat().st_size)
        mounted = self.old / M2
        self.mounts.add(mounted)
        before = {p: p.read_bytes() for p in (bad, changed, mounted)}
        self.deliver()
        for path, data in before.items():
            self.assertEqual(path.read_bytes(), data)

    def test_incomplete_later_release_does_not_count(self):
        incomplete = release(self.history, 101)
        (incomplete / M1).unlink()
        self.deliver()
        self.assertTrue((self.previous / M2).is_file())
        self.assertTrue((incomplete / M2).is_file())

    def test_pending_notarization_does_not_displace_a_build(self):
        pending = release(self.history, 101, (M2,))
        path = pending / "release-manifest.json"
        manifest = json.loads(path.read_text())
        manifest["installers"][0]["notarization"] = {"submitted": True, "appStapled": False}
        path.write_text(json.dumps(manifest))
        self.deliver()
        self.assertTrue((self.previous / M2).is_file())
        self.assertTrue((pending / M2).is_file())

    def test_mount_check_failure_and_retry(self):
        with patch.object(delivery, "mounted_images", side_effect=OSError("no mount list")):
            with self.assertRaises(OSError):
                self.deliver()
        self.assertTrue((self.old / M1).is_file())
        self.mounts.add(self.old / M1)
        self.deliver()
        self.assertTrue((self.old / M2).is_file())
        self.mounts.clear()
        self.deliver()
        self.assertFalse((self.old / M1).exists())
        self.assertFalse((self.old / M2).exists())

    def test_failed_delivery_never_prunes_or_overwrites(self):
        self.target.mkdir()
        conflict = self.target / M2
        conflict.write_bytes(b"different")
        with self.assertRaises(ERRORS):
            self.deliver()
        self.assertEqual(conflict.read_bytes(), b"different")
        self.assertTrue(all((self.old / f).is_file() for f in (M1, M2)))

    def test_invalid_new_image_never_prunes(self):
        (self.current / M2).write_bytes(b"damaged")
        with self.assertRaises(ERRORS):
            self.deliver()
        self.assertTrue(all((self.old / f).is_file() for f in (M1, M2)))

    def test_changed_notes_or_missing_checksums_do_not_trigger_pruning(self):
        notes = self.current / "RELEASE-NOTES.txt"
        original = notes.read_bytes()
        notes.write_text("Changed since verification")
        with self.assertRaises(ValueError):
            self.deliver()
        notes.write_bytes(original)
        (self.current / "SHA256SUMS").unlink()
        with self.assertRaises(ValueError):
            self.deliver()
        self.assertFalse(self.target.exists())
        self.assertTrue(all((self.old / f).is_file() for f in (M1, M2)))

    def test_symlinked_new_image_rejected_even_if_hash_matches(self):
        image = self.current / M2
        outside = self.checkout / M2
        image.rename(outside)
        image.symlink_to(outside)
        with self.assertRaises(ERRORS):
            self.deliver()
        self.assertTrue(outside.is_file())
        self.assertTrue((self.old / M2).is_file())

    def test_dry_run_and_idempotent_dual_delivery(self):
        self.current = release(self.current.parent, 102)
        self.deliver(dry_run=True)
        target = self.history / self.current.name
        self.assertFalse(target.exists())
        self.assertTrue(all((self.old / f).is_file() for f in (M1, M2)))
        self.deliver()
        self.deliver()
        for filename in (M1, M2):
            self.assertEqual(digest(target / filename), digest(self.current / filename))

    def test_application_cleanup_follows_successful_delivery_only(self):
        args = ["deliver_installers.py", self.current.name]
        with patch.object(delivery, "main_checkout", return_value=self.main), \
                patch.object(delivery, "deliver") as installer, \
                patch.object(delivery, "retain_apps") as apps, \
                patch.object(sys, "argv", args):
            delivery.main()
            apps.assert_called_once_with(self.main, dry_run=False)
            args.append("--dry-run")
            delivery.main()
            apps.assert_called_with(self.main, dry_run=True)
            self.assertEqual(apps.call_count, 2)
            args.pop()
            installer.side_effect = ValueError("delivery failed")
            with self.assertRaises(ValueError):
                delivery.main()
            self.assertEqual(apps.call_count, 2)

    @unittest.skipUnless(sys.platform == "darwin", "Exercises the macOS packaging command and mount query")
    def test_package_command_delivers_from_a_linked_worktree(self):
        tools = self.main / "Tools"
        tools.mkdir()
        for name in ("package_skywave.sh", "deliver_installers.py", "retain_apps.py",
                     "retire_xcode_apps.py"):
            shutil.copy2(Path(delivery.__file__).parent / name, tools / name)
        def git(*args):
            subprocess.run(["git", *args], cwd=self.main, check=True, capture_output=True)
        git("init", "-q")
        git("add", "Tools")
        git("-c", "user.name=Test", "-c", "user.email=test@example.invalid",
            "-c", "commit.gpgSign=false", "commit", "-qm", "Packaging fixture")
        linked = self.main.parent / "linked"
        git("worktree", "add", "--detach", str(linked))
        release(linked / ".build/releases", 100, (M2,))
        command = ["bash", "Tools/package_skywave.sh", "--deliver", "0.6.0", "100"]
        subprocess.run(command + ["--dry-run"], cwd=linked, check=True, capture_output=True)
        self.assertFalse(self.target.exists())
        subprocess.run(command, cwd=linked, check=True, capture_output=True)
        self.assertFalse((self.old / M1).exists())
        self.assertTrue((self.previous / M2).is_file())
        self.assertTrue((self.target / M2).is_file())
        self.assertFalse((linked / "Deliverables").exists())


if __name__ == "__main__":
    unittest.main()
