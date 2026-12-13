"""Check the installed Linux tree against signed npm audit output."""
import base64
import json
from pathlib import Path
import sys

version = sys.argv[1]
with open("package-lock.json") as f:
    packages = json.load(f)["packages"]
with open("audit.json") as f:
    audit = json.load(f)
# npm records optional packages for other operating systems in the lockfile.
# Require precisely the two installed packages, even if a third is unaudited.
root = "node_modules/@openai/codex"
expected = {root: version, root + "/node_modules/@openai/codex-linux-x64": version + "-linux-x64"}
actual = {str(p.parent) for p in Path("node_modules").rglob("package.json")}
if actual != set(expected) or audit["invalid"] or audit["missing"] or len(audit["verified"]) != 2:
    sys.exit("Codex registry signature or release provenance check failed")

verified = set()
for pkg in audit["verified"]:
    location = pkg["location"]
    if location not in expected or pkg["name"] != "@openai/codex" or pkg["version"] != expected[location]:
        sys.exit("Unexpected Codex dependency")
    installed = packages[location]
    manifest = json.loads((Path(location) / "package.json").read_text())
    if manifest["name"] != pkg["name"] or manifest["version"] != pkg["version"]:
        sys.exit("Codex installed package differs from the signed release")
    for attestation in pkg["attestationBundles"]:
        if attestation["predicateType"] != "https://slsa.dev/provenance/v1":
            continue
        envelope = attestation["bundle"]["dsseEnvelope"]
        statement = json.loads(base64.b64decode(envelope["payload"]))
        workflow = statement["predicate"]["buildDefinition"]["externalParameters"]["workflow"]
        subject, = statement["subject"]
        integrity = "sha512-" + base64.b64encode(bytes.fromhex(subject["digest"]["sha512"])).decode()
        if (workflow["repository"] == "https://github.com/openai/codex"
                and workflow["ref"] == "refs/tags/rust-v" + version
                and installed["version"] == pkg["version"] and installed["integrity"] == integrity):
            verified.add(location)
if verified != set(expected):
    sys.exit("Codex registry signature or release provenance check failed")
print("Codex CLI and Linux x64 package verified")
