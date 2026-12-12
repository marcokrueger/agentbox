"""Filesystem failures that are difficult to produce portably with shell fixtures."""
import os
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest.mock import patch

folders = runpy.run_path("host/agentbox-folders")
update = runpy.run_path("bin/update-autostart.py")["update"]


class StorageTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def test_device_change(self):
        (self.root / "file").touch()
        original = os.stat
        device = self.root.stat().st_dev

        def other_device(path, *args, **kwargs):
            entry = original(path, *args, **kwargs)
            if path == "file":
                fields = list(entry)
                fields[2] = device + 1
                return os.stat_result(fields)
            return entry

        with patch.object(os, "stat", other_device):
            with self.assertRaisesRegex(ValueError, "unexpected device"):
                folders["tree_size"](self.root)

    def test_nested_owner(self):
        fields = list(self.root.stat())
        fields[4] = os.getuid() + 1
        with self.assertRaisesRegex(ValueError, "unsafe directory"):
            folders["check_directory"](os.stat_result(fields), "nested", self.root.stat().st_dev)

    def test_failed_publication_preserves_list(self):
        path = self.root / "autostart"
        path.write_text("demo\n")
        for operation in ("fsync", "replace"):
            with patch.object(os, operation, side_effect=OSError("disk failure")):
                with self.assertRaisesRegex(OSError, "disk failure"):
                    update(path, "demo", "off")
            self.assertEqual(path.read_text(), "demo\n")
            self.assertFalse(list(self.root.glob(".autostart-*")))


if __name__ == "__main__":
    unittest.main()
