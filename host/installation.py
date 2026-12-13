"""Root-only installation record. Never infer ownership from a username alone."""
import fcntl
import json
import os
from pathlib import Path
import pwd
import re
import stat
import subprocess
import sys
import tempfile

STATE = Path("/var/lib/agentbox/installation.json")
HOME = Path("/home/sandbox")
DATA = Path("/data/agent-sandbox")
# Only these paths can be registered for removal. Never remove entire /etc trees.
BASE_FILES = (
    "/etc/sudoers.d/agentbox-sandbox", "/etc/sudoers.d/agentbox-guard",
    "/usr/local/lib/agentbox-guard", "/etc/systemd/system/sandbox-guard.service",
    "/etc/agent-sandbox/sandbox-guard.nft",
)
SSH_FILES = ("/etc/ssh/sshd_config.d/20-agent-sandbox.conf", "/usr/local/bin/msb-ssh-gate",
             "/usr/local/lib/agentbox-folders")
FOLDER_FILES = ("/etc/agent-sandbox/agentbox-offline.yaml", "/usr/local/bin/msb-ssh-gate",
                "/usr/local/lib/agentbox-folders")
BOOT_FILES = ("/etc/systemd/system/agentbox-after-mount.service",)
MARKERS = {
    BASE_FILES[2]: "sandbox_guard",
    BASE_FILES[3]: "/etc/agent-sandbox/sandbox-guard.nft",
    BASE_FILES[4]: "table inet sandbox_guard",
    SSH_FILES[0]: "ForceCommand /usr/local/bin/msb-ssh-gate",
    SSH_FILES[1]: "SSH_ORIGINAL_COMMAND",
    SSH_FILES[2]: "agentbox-local",
    FOLDER_FILES[0]: "policy: none",
    BOOT_FILES[0]: "agentbox-autostart.service",
}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def directory_id(path):
    # Device numbers can change across reboots. Use filesystem ID and birth time.
    st = path.lstat()
    require(stat.S_ISDIR(st.st_mode), f"expected real directory: {path}")
    fsid = subprocess.check_output(["stat", "-f", "-c", "%i", path], text=True).strip()
    birth = subprocess.check_output(["stat", "-c", "%w", path], text=True,
                                    env=dict(os.environ, TZ="UTC", LC_ALL="C")).strip()
    return [fsid, st.st_ino, birth]


def identity():
    account = pwd.getpwnam("sandbox")
    require(account.pw_uid > 0 and account.pw_dir == str(HOME)
            and HOME.lstat().st_uid == account.pw_uid, "unexpected sandbox identity or home")
    return [account.pw_uid, account.pw_gid, directory_id(HOME)]


def check_privileges():
    groups = set(subprocess.check_output(["id", "-Gn", "sandbox"], text=True).split())
    status = subprocess.check_output(["passwd", "-S", "sandbox"], text=True).split()
    require(groups <= {"sandbox", "kvm"} and status[1] == "L",
            "expected locked sandbox account with only sandbox/kvm groups")


def store(record):
    with tempfile.NamedTemporaryFile(mode="w", dir=STATE.parent, delete=False) as tmp:
        try:
            json.dump(record, tmp, sort_keys=True)
            tmp.flush()
            os.fsync(tmp.fileno())
            os.replace(tmp.name, STATE)
        finally:
            Path(tmp.name).unlink(missing_ok=True)


def load(operator):
    require(STATE.is_file() and not STATE.is_symlink(),
            "No ownership record. Use stage 1 for a new host or setup-folders.sh --register-existing for a verified legacy installation.")
    info = STATE.stat()
    require(info.st_uid == 0 and not info.st_mode & 0o077, "unsafe installation record")
    record = json.loads(STATE.read_text())
    require(record["operator"] == operator and record["operator_uid"] == pwd.getpwnam(operator).pw_uid,
            "operator identity changed")
    require(record["account"] == identity(), "sandbox account or home has changed")
    check_privileges()
    return record


def reserve(record, paths):
    for name in paths:
        path = Path(name)
        require(not path.is_symlink(), f"refusing symlink at {name}")
        if name not in record["files"]:
            require(not path.exists(), f"refusing unmanaged installation file {name}")
            record["files"].append(name)


def verify_file(name, operator):
    """Reject unexpected replacements, including on partial installations."""
    path = Path(name)
    if not os.path.lexists(path):
        return
    info = path.lstat()
    require(stat.S_ISREG(info.st_mode) and info.st_uid == 0
            and not info.st_mode & 0o022, f"unsafe installation file {path}")
    text = path.read_text().strip()
    if name in (BASE_FILES[0], f"/etc/sudoers.d/{operator}-sandbox"):
        expected = f"{operator} ALL=(sandbox) NOPASSWD: ALL"
        recognized = text == expected
    elif name == BASE_FILES[1]:
        recognized = text == f'{operator},sandbox ALL=(root) NOPASSWD: /usr/local/lib/agentbox-guard ""'
    else:
        recognized = MARKERS[name] in text
    require(recognized, f"unrecognized installation file {name}")


def register(operator, legacy):
    record = dict(operator=operator, operator_uid=pwd.getpwnam(operator).pw_uid,
                  files=[], storage=None, legacy=legacy)
    if legacy:
        # Explicit operator attestation plus independent checks of the old installation.
        require(os.path.ismount(DATA.parent) and (HOME / ".microsandbox").is_symlink()
                and (HOME / ".microsandbox").readlink() == DATA / "msb",
                "expected the existing Agentbox storage link and mounted /data")
        require(DATA.lstat().st_uid == 0 and not DATA.lstat().st_mode & 0o022,
                "untrusted storage root")
        msb = (DATA / "msb").lstat()
        require(stat.S_ISDIR(msb.st_mode) and msb.st_uid == pwd.getpwnam("sandbox").pw_uid
                and not msb.st_mode & 0o077, "unexpected microsandbox storage")
        record["storage"] = directory_id(DATA)
        rule = f"/etc/sudoers.d/{operator}-sandbox"
        candidates = [*BASE_FILES, *SSH_FILES, *FOLDER_FILES, rule]
        for name in dict.fromkeys(candidates):
            if not os.path.lexists(name):
                continue
            verify_file(name, operator)
            record["files"].append(name)
        # Early installs had the service and rules but no privileged check helper.
        require((BASE_FILES[0] in record["files"] or rule in record["files"])
                and all(f in record["files"] for f in BASE_FILES[3:]),
                "missing legacy Agentbox markers")
    else:
        try:
            pwd.getpwnam("sandbox")
        except KeyError:
            pass
        else:
            raise ValueError("sandbox account already exists. Refusing automatic adoption")
        require(not os.path.lexists(HOME), "sandbox home already exists")
        reserve(record, BASE_FILES)
        subprocess.run(["useradd", "--create-home", "--shell", "/bin/bash",
                        "--comment", "microsandbox coding agents", "--user-group", "sandbox"], check=True)
    record["account"] = identity()
    check_privileges()
    store(record)
    return record


def check_storage(record):
    require(os.path.ismount(DATA.parent), "/data is not mounted. Storage and credentials would remain")
    require(record["storage"] and directory_id(DATA) == record["storage"],
            "unregistered or replaced Agentbox storage directory")


def manage(action, operator):
    require(re.fullmatch(r"[a-z_][a-z0-9_-]{0,31}", operator) and operator not in ("root", "sandbox")
            and pwd.getpwnam(operator).pw_uid > 0, "invalid operator")
    if action in ("init", "register") and not os.path.lexists(STATE):
        register(operator, action == "register")
    record = load(operator)
    if action == "storage":
        require(os.path.ismount(DATA.parent), "mount /data first")
        reserve(record, ["/usr/local/lib/agentbox-folders"])
        if record["storage"] is None:
            DATA.mkdir(mode=0o755)  # refuses preexisting data
            DATA.chmod(0o755)
            record["storage"] = directory_id(DATA)
        check_storage(record)
    elif action == "folders":
        check_storage(record)
        reserve(record, (*FOLDER_FILES, BASE_FILES[1], BASE_FILES[2]))
    elif action == "ssh":
        reserve(record, SSH_FILES)
    elif action == "boot":
        reserve(record, BOOT_FILES)
    elif action == "init":
        reserve(record, BASE_FILES)
    elif action == "rollback":
        if record["storage"] is not None:
            check_storage(record)
        roots = [HOME, DATA] if record["storage"] else [HOME]
        for line in Path("/proc/self/mountinfo").read_text().splitlines():
            mount = Path(line.split()[4])
            require(not any(mount.is_relative_to(root) for root in roots),
                    f"unmount {mount} before rollback")
        allowed = {*BASE_FILES, *SSH_FILES, *FOLDER_FILES, *BOOT_FILES,
                   f"/etc/sudoers.d/{operator}-sandbox"}
        require(set(record["files"]) <= allowed, "unexpected paths in ownership record")
        for path in record["files"]:
            verify_file(path, operator)
        print("storage" if record["storage"] else "no-storage")
        for path in record["files"]:
            print(path)
        return
    elif action != "register":
        raise ValueError("unknown installation action")
    store(record)


if __name__ == "__main__":
    try:
        require(os.geteuid() == 0 and len(sys.argv) == 3, "run via the root setup scripts")
        STATE.parent.mkdir(mode=0o700, exist_ok=True)
        info = STATE.parent.lstat()
        require(stat.S_ISDIR(info.st_mode) and info.st_uid == 0 and not info.st_mode & 0o077,
                "unsafe state directory")
        with (STATE.parent / "lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            manage(*sys.argv[1:])
    except (OSError, KeyError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(f"Agentbox installation refused: {error}")
