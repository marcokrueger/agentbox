"""Reconcile both authorization files as sandbox. Agentbox owns both lists."""
import fcntl
import os
from pathlib import Path
import stat
import sys
import tempfile


def existing(path):
    if not os.path.lexists(path):
        return None
    if not stat.S_ISREG(path.lstat().st_mode):
        raise ValueError(f"refusing non-regular file {path}")
    return path.read_bytes()


def replace(path, data):
    if data is None:
        path.unlink(missing_ok=True)
        return
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        try:
            tmp.write(data)
            tmp.flush()
            os.fsync(tmp.fileno())
            os.replace(tmp.name, path)
        finally:
            Path(tmp.name).unlink(missing_ok=True)


def rotate(home, key):
    outer = home / ".ssh/authorized_keys"
    inner = home / ".microsandbox/ssh/authorized_keys"
    def prepare(folder):
        folder.mkdir(mode=0o700, exist_ok=True)
        if folder.is_symlink():
            raise ValueError(f"refusing SSH directory symlink {folder}")
        folder.chmod(0o700)
    prepare(outer.parent)
    line = b"" if key == "--revoke" else (key + "\n").encode()
    restricted = b'restrict,command="/usr/local/bin/msb-ssh-gate" ' + line if line else b""
    lock = os.open(outer.parent, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not line:
            # Revocation must close the host gate even when /data is locked.
            replace(outer, b"")
        if not inner.parent.parent.is_dir():
            raise ValueError("microsandbox storage unavailable. Mount /data and retry")
        prepare(inner.parent)
        if not line:
            replace(inner, b"")
            return
        old_outer, old_inner = existing(outer), existing(inner)
        if (old_outer, old_inner) == (restricted, line):
            outer.chmod(0o600)
            inner.chmod(0o600)
            return
        # The files may live on different filesystems. Close the outer gate
        # while changing the inner list so a partial rotation fails closed.
        replace(outer, b"")
        try:
            replace(inner, line)
            replace(outer, restricted)
        except BaseException:
            replace(inner, old_inner)
            replace(outer, old_outer)
            raise
    finally:
        os.close(lock)


if __name__ == "__main__":
    try:
        rotate(Path("/home/sandbox"), sys.argv[1])
    except (OSError, ValueError) as error:
        sys.exit(f"SSH authorization failed: {error}")
