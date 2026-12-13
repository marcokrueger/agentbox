"""Host lifecycle operations on temporary state, never on a real service account."""
import hashlib
import io
from contextlib import redirect_stdout
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

installation = runpy.run_path("host/installation.py")
manage = installation["manage"]
migrate = runpy.run_path("host/migrate-storage.py")["migrate"]
rotate = runpy.run_path("host/ssh-keys.py")["rotate"]


class HostTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.home = self.root / "sandbox"
        self.data = self.root / "data"
        self.state = self.root / "installation.json"
        self.enterContext(patch.dict(manage.__globals__, STATE=self.state, HOME=self.home, DATA=self.data))
        self.operator = SimpleNamespace(pw_uid=1000)

    def test_existing_account_refused_before_changes(self):
        with patch("pwd.getpwnam", return_value=self.operator), patch("subprocess.run") as run:
            with self.assertRaisesRegex(ValueError, "automatic adoption"):
                manage("init", "operator")
            run.assert_not_called()
        self.assertFalse(self.state.exists())

    def test_missing_ownership_record(self):
        with patch("pwd.getpwnam", return_value=self.operator):
            for action in ("rollback", "storage", "folders", "ssh"):
                with self.assertRaisesRegex(ValueError, "ownership record"):
                    manage(action, "operator")

    def test_rollback_requires_same_account_and_mounted_storage(self):
        self.data.mkdir()
        identity = [1200, 1200, ["filesystem", 1, "birth"]]
        installation["store"](dict(operator="operator", operator_uid=1000, account=identity,
                                   storage=installation["directory_id"](self.data), files=[]))
        self.assertEqual(self.state.stat().st_mode & 0o777, 0o600)
        original = Path.stat

        def stat(path, **kwargs):
            st = original(path, **kwargs)
            if path == self.state:
                return SimpleNamespace(st_mode=st.st_mode, st_uid=0)
            return st

        self.enterContext(patch.object(Path, "stat", stat))
        self.enterContext(patch("pwd.getpwnam", return_value=self.operator))
        self.enterContext(patch.dict(manage.__globals__, identity=lambda: identity, check_privileges=lambda: None))
        with patch("os.path.ismount", return_value=True), redirect_stdout(io.StringIO()) as result:
            manage("rollback", "operator")
            self.assertEqual(result.getvalue(), "storage\n")
        with patch("os.path.ismount", return_value=False):
            with self.assertRaisesRegex(ValueError, "not mounted"):
                manage("rollback", "operator")
        identity[0] += 1
        with self.assertRaisesRegex(ValueError, "account or home"):
            manage("rollback", "operator")

    def test_foreign_storage_or_file(self):
        self.data.mkdir()
        record = {"files": [], "storage": installation["directory_id"](self.data)}
        self.data.rename(self.root / "saved")
        self.data.mkdir()
        with patch("os.path.ismount", return_value=True):
            with self.assertRaisesRegex(ValueError, "replaced"):
                installation["check_storage"](record)
        with self.assertRaisesRegex(ValueError, "unmanaged"):
            installation["reserve"](record, [str(self.data)])

    def test_rotation_restores_both_lists(self):
        (self.home / ".microsandbox").mkdir(parents=True)
        rotate(self.home, "test original")
        outer = self.home / ".ssh/authorized_keys"
        inner = self.home / ".microsandbox/ssh/authorized_keys"
        original = (outer.read_bytes(), inner.read_bytes())
        replace = rotate.__globals__["replace"]

        def fail(path, content):
            if path == outer and b"replacement" in content:
                raise OSError("disk full")
            replace(path, content)

        with patch.dict(rotate.__globals__, replace=fail):
            with self.assertRaisesRegex(OSError, "disk full"):
                rotate(self.home, "test replacement")
        self.assertEqual((outer.read_bytes(), inner.read_bytes()), original)

    def test_revoke_with_storage_locked_closes_outer_gate(self):
        (self.home / ".microsandbox").mkdir(parents=True)
        rotate(self.home, "test original")
        (self.home / ".microsandbox").rename(self.root / "unmounted")
        with self.assertRaisesRegex(ValueError, "storage unavailable"):
            rotate(self.home, "--revoke")
        self.assertEqual((self.home / ".ssh/authorized_keys").read_bytes(), b"")
        (self.root / "unmounted").rename(self.home / ".microsandbox")
        rotate(self.home, "--revoke")
        self.assertEqual((self.home / ".microsandbox/ssh/authorized_keys").read_bytes(), b"")

    def runtime(self, running=False):
        self.data.mkdir()
        for directory in ("lib", "bin", "ssh", "sandboxes/demo", "snapshots", "db"):
            (self.home / directory).mkdir(parents=True)
        binary = self.home / "bin/msb"
        binary.write_text('#!/bin/sh\nif [ "$2" = --running ]; then ' +
                          ('echo demo' if running else ':') + '; else echo demo; fi\n')
        binary.chmod(0o700)
        (self.home / "ssh/authorized_keys").write_text("client")
        (self.home / "db/database").write_text("state")
        (self.home / "snapshots/checkpoint").write_text("template")
        (self.home / "sandboxes/demo/disk").write_text("disk")
        self.enterContext(patch.dict(migrate.__globals__,
                          RUNTIME={"bin/msb": hashlib.sha256(binary.read_bytes()).hexdigest()}))

    def test_complete_migration_and_rerun(self):
        self.runtime()
        migrate(self.home, self.data)
        migrate(self.home, self.data)
        self.assertEqual(self.home.readlink(), self.data)
        self.assertEqual((self.data / "ssh/authorized_keys").read_text(), "client")
        self.assertEqual((self.data / "db/database").read_text(), "state")
        self.assertEqual((self.data / "snapshots/checkpoint").read_text(), "template")
        self.assertEqual((self.data / "sandboxes/demo/disk").read_text(), "disk")
        self.assertFalse(list(self.root.glob(".microsandbox.old-*")))

    def test_running_vm_refused(self):
        self.runtime(running=True)
        with self.assertRaisesRegex(ValueError, "stop all"):
            migrate(self.home, self.data)
        self.assertFalse(self.home.is_symlink())
        self.assertFalse(list(self.data.iterdir()))

    def test_copy_failure_preserves_original(self):
        self.runtime()
        real_run = subprocess.run

        def damaged_copy(*args, **kwargs):
            result = real_run(*args, **kwargs)
            if args[0][0] == "cp":
                (args[0][-1] / "ssh/authorized_keys").write_text("corrupt")
            return result

        with patch("subprocess.run", side_effect=damaged_copy):
            with self.assertRaisesRegex(ValueError, "verification failed"):
                migrate(self.home, self.data)
        self.assertEqual((self.home / "ssh/authorized_keys").read_text(), "client")
        self.assertFalse(list(self.data.iterdir()))

    def test_failed_inventory_check_restores_home(self):
        self.runtime()
        with patch.dict(migrate.__globals__, inventory=lambda p: [] if p.is_symlink() else ["demo"]):
            with self.assertRaisesRegex(ValueError, "inventory changed"):
                migrate(self.home, self.data)
        self.assertFalse(self.home.is_symlink())
        self.assertEqual((self.home / "sandboxes/demo/disk").read_text(), "disk")


if __name__ == "__main__":
    unittest.main()
