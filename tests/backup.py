"""Backup lifecycle with real private files and a simulated msb boundary."""
import errno
import fcntl
import json
import os
from pathlib import Path
import runpy
import signal
import stat
import subprocess
import tempfile
import unittest
from unittest.mock import patch

backup = runpy.run_path("bin/agentbox-backup")["backup"]
module = backup.__globals__
real_run = module["run"]


class BackupTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.dest = self.root / "backup dir"
        self.msb = self.root / "msb"
        self.msb.mkdir()
        self.record = dict(name="demo", status="Running", created_at="2026-12-12T12:15:12Z",
                           config={"mounts": [], "labels": {}}, active_config=None)
        self.calls = []
        self.failure = None
        self.enterContext(patch.dict(os.environ, HOME=tmp.name))
        self.enterContext(patch.dict(module, HOME=str(self.msb), ASB=[], MSB=["msb"],
                                     GUARD=["guard"], run=self.run_command))
        self.enterContext(patch.object(signal, "signal"))
        self.addCleanup(os.umask, os.umask(0o022))

    def run_command(self, cmd, *args, **kw):
        self.calls.append((cmd, *args))
        if cmd == "guard":
            if self.failure in ("guard", "export-and-guard") and self.record["status"] == "Stopped":
                raise ValueError("guard missing")
        elif cmd == "msb":
            if args[0] == "inspect":
                return json.dumps(self.record)
            if args[0] == "stop":
                self.record["status"] = "Stopped"
            if args[0] == "start":
                self.assertEqual(self.calls[-2], ("guard",))
                self.record["status"] = "Running"
            if args[:2] == ("snapshot", "export"):
                self.assertIn("--with-parents", args)
                Path(args[-1]).write_bytes(b"SECRET")
                if self.failure in ("export", "export-and-guard"):
                    raise InterruptedError("export interrupted")
                if self.failure == "replaced":
                    self.record["created_at"] = "2026-12-13T00:00:00Z"
        else:
            if cmd == "cat":
                self.assertEqual(stat.S_IMODE(os.fstat(kw["stdout"].fileno()).st_mode), 0o600)
                if self.failure == "copy":
                    kw["stdout"].write(b"partial")
                    raise OSError()
            return real_run(cmd, *args, **kw)

    def simulate(self, exists=False):
        with patch.dict(module, group_exists=lambda group: exists):
            backup("demo", self.dest)

    def test_running_and_relocation(self):
        self.simulate()
        self.assertEqual(self.record["status"], "Running")
        self.assertEqual(list(self.msb.iterdir()), [])
        moved = self.root / "moved"
        self.dest.rename(moved)
        self.assertEqual(len(list(moved.iterdir())), 2)
        for f in moved.iterdir():
            self.assertEqual(stat.S_IMODE(f.stat().st_mode), 0o600)
        subprocess.run(["sha256sum", "-c", next(moved.glob("*.sha256")).name],
                       cwd=moved, check=True)

    def test_interruption_and_copy_failure(self):
        for self.failure in ("export", "copy"):
            with self.assertRaises(OSError):
                self.simulate()
            self.assertEqual(list(self.msb.iterdir()), [])
            self.assertEqual(list(self.dest.iterdir()), [])
            self.assertEqual(self.record["status"], "Running")

    def test_no_restart_if_guard_disappears(self):
        self.failure = "guard"
        with self.assertRaisesRegex(ValueError, "guard missing"):
            self.simulate()
        self.assertEqual(self.record["status"], "Stopped")
        self.assertEqual(list(self.msb.iterdir()), [])

    def test_no_restart_of_replacement(self):
        self.failure = "replaced"
        with self.assertRaisesRegex(ValueError, "changed during backup"):
            self.simulate()
        self.assertEqual(self.record["status"], "Stopped")
        self.assertEqual(list(self.msb.iterdir()), [])

    def test_reject_mounts_and_malformed_config(self):
        for config in ({"mounts": ["/data/jobs"], "labels": {}},
                       {"mounts": [], "labels": {"agentbox-local": "yes"}},
                       {"mounts": None, "labels": {}}):
            self.record["active_config"] = config
            with self.assertRaisesRegex(ValueError, "backup unavailable"):
                self.simulate()
        self.assertTrue(all(call[:2] == ("msb", "inspect") for call in self.calls))

    def test_stopped_and_recreated(self):
        self.record["status"] = "Stopped"
        self.simulate()
        self.simulate(exists=True)
        self.record["created_at"] = "2026-12-12T13:15:12Z"
        self.simulate()
        captures = [c for c in self.calls if c[1:3] in
                    (("snapshot", "create"), ("snapshot", "checkpoint"))]
        self.assertEqual(captures[0][-1], captures[1][-1])
        self.assertNotEqual(captures[0][-1], captures[2][-1])
        self.assertIn("--sandbox", captures[1])
        self.assertFalse(any(c[:2] in (("msb","start"), ("msb","stop")) for c in self.calls))

    def test_primary_error_preserved_when_cleanup_fails(self):
        self.failure = "export-and-guard"
        with self.assertRaisesRegex(InterruptedError, "export interrupted"):
            self.simulate()
        self.assertEqual(self.record["status"], "Stopped")
        self.assertEqual(list(self.msb.iterdir()), [])

    def test_publish_fallback_without_hardlinks(self):
        with patch.object(os, "link", side_effect=OSError(errno.EOPNOTSUPP, "no hardlinks")):
            self.simulate()
        self.assertEqual(len(list(self.dest.iterdir())), 2)
        for f in self.dest.iterdir():
            self.assertEqual(stat.S_IMODE(f.stat().st_mode), 0o600)
        subprocess.run(["sha256sum", "-c", next(self.dest.glob("*.sha256")).name],
                       cwd=self.dest, check=True)

    def test_fallback_refuses_collision(self):
        src, dst = self.root / "source", self.root / "existing"
        src.write_text("backup")
        dst.write_text("unrelated")
        with patch.object(os, "link", side_effect=OSError(errno.EOPNOTSUPP, "no hardlinks")):
            with self.assertRaises(FileExistsError):
                module["publish_file"](src, dst)
        self.assertEqual(dst.read_text(), "unrelated")
        self.assertEqual(src.read_text(), "backup")

    def test_concurrent_same_name(self):
        lock = self.root / ".cache/agentbox/backup-demo.lock"
        lock.parent.mkdir(parents=True)
        with lock.open("a") as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            with self.assertRaises(BlockingIOError):
                self.simulate()
        self.assertFalse(self.calls)


if __name__ == "__main__":
    unittest.main()
