"""Offline regression fixtures for the post-npm audit checks."""
import base64
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

VERIFY = Path("guest/verify-codex.py").resolve()
ROOT = "node_modules/@openai/codex"
LINUX = ROOT + "/node_modules/@openai/codex-linux-x64"


class CodexTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.audit = dict(verified=[], missing=[], invalid=[])
        self.packages = {ROOT + "/node_modules/@openai/codex-win32-x64": {"optional": True}}
        for path, version in ((ROOT, "1.0.0"), (LINUX, "1.0.0-linux-x64")):
            directory = self.root / path
            directory.mkdir(parents=True)
            package = dict(name="@openai/codex", version=version)
            (directory / "package.json").write_text(json.dumps(package))
            digest = b"x" * 64
            self.packages[path] = dict(version=version, integrity="sha512-" + base64.b64encode(digest).decode())
            workflow = dict(repository="https://github.com/openai/codex", ref="refs/tags/rust-v1.0.0")
            statement = dict(subject=[dict(digest=dict(sha512=digest.hex()))],
                             predicate=dict(buildDefinition=dict(externalParameters=dict(workflow=workflow))))
            payload = base64.b64encode(json.dumps(statement).encode()).decode()
            bundle = dict(predicateType="https://slsa.dev/provenance/v1",
                          bundle=dict(dsseEnvelope=dict(payload=payload)))
            self.audit["verified"].append(dict(package, location=path, attestationBundles=[bundle]))

    def verify(self, success=False):
        (self.root / "audit.json").write_text(json.dumps(self.audit))
        (self.root / "package-lock.json").write_text(json.dumps(dict(packages=self.packages)))
        result = subprocess.run([sys.executable, "-I", VERIFY, "1.0.0"], cwd=self.root, capture_output=True)
        self.assertEqual(result.returncode == 0, success, result.stderr)
        self.assertNotIn(b"Traceback", result.stderr)

    def test_uninstalled_optional_package(self):
        self.verify(success=True)

    def test_unexpected_installed_package(self):
        extra = self.root / "node_modules/extra"
        extra.mkdir()
        (extra / "package.json").write_text("{}")
        self.verify()

    def test_missing_or_invalid_signatures(self):
        for key in ("missing", "invalid"):
            self.audit[key] = [LINUX]
            self.verify()
            self.audit[key] = []

    def test_duplicate_attestation(self):
        self.audit["verified"][1] = self.audit["verified"][0]
        self.verify()

    def test_wrong_digest(self):
        self.packages[LINUX]["integrity"] = "sha512-wrong"
        self.verify()

    def test_mismatched_release(self):
        (self.root / ROOT / "package.json").write_text('{"name":"@openai/codex","version":"2"}')
        self.verify()


if __name__ == "__main__":
    unittest.main()
