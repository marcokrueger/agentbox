"""Copy an idle microsandbox home as sandbox. Verify before switching."""
import hashlib
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile

RUNTIME = {
    "bin/msb": "961758fc374ebf20973ccef68245beb7f06f87bc553027e2103e50d51fc73637",
    "lib/libkrunfw.so.5.6.1": "2b7ac057570c7b83ea418ddb88e5b6f1767427c3bf341837cc47123fdc83e161",
}


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def manifest(root):
    device = root.stat().st_dev
    result = {}
    def visit(directory):
        for path in directory.iterdir():
            st = path.lstat()
            if stat.S_ISDIR(st.st_mode) and st.st_dev != device:
                raise ValueError(f"nested filesystem: {path}")
            if stat.S_ISDIR(st.st_mode):
                visit(path)
                value = None
            elif stat.S_ISREG(st.st_mode):
                value = digest(path)
            elif stat.S_ISLNK(st.st_mode):
                value = os.readlink(path)
            else:
                raise ValueError(f"unsupported special file, stop all services first: {path}")
            result[path.relative_to(root)] = (st.st_mode, st.st_uid, st.st_gid, value)
    visit(root)
    return result


def inventory(source):
    return sorted(subprocess.check_output([source / "bin/msb", "ls", "--quiet"],
                  env=dict(os.environ, MSB_HOME=str(source), MSB_BACKEND="local")).splitlines())


def require_idle(source, target):
    for line in Path("/proc/self/mountinfo").read_text().splitlines():
        # Both mount roots are fixed absolute paths without whitespace.
        mount = Path(line.split()[4])
        if mount.is_relative_to(source) or mount.is_relative_to(target):
            raise ValueError("unmount nested filesystems before migration")
    for relative, expected in RUNTIME.items():
        path = source / relative
        if not path.is_file() or path.is_symlink() or digest(path) != expected:
            raise ValueError(f"unexpected microsandbox runtime: {relative}")
    names = subprocess.check_output([source / "bin/msb", "ls", "--running", "--quiet"],
                                    env=dict(os.environ, MSB_HOME=str(source), MSB_BACKEND="local"))
    if names.strip():
        raise ValueError("stop all VMs before migrating storage")


def migrate(source, target, keep_source=False):
    if target.is_symlink() or not target.is_dir():
        raise ValueError("expected private storage directory")
    if source.is_symlink():
        if source.readlink() != target:
            raise ValueError("unexpected microsandbox home link")
        return
    if not source.is_dir() or any(target.iterdir()):
        raise ValueError("missing source or nonempty destination. No data replaced")
    require_idle(source, target)
    before = inventory(source)
    with tempfile.TemporaryDirectory(dir=target, prefix=".copy-") as work:
        copy = Path(work)
        subprocess.run(["cp", "-a", "--sparse=always", "--", str(source) + "/.", copy], check=True)
        copy.chmod(0o700)
        copied = manifest(copy)
        # Even a read-only msb list updates its state database. Check for
        # concurrent changes without running msb on the source again.
        if manifest(source) != copied:
            raise ValueError("copy verification failed. Original home remains active")
        for entry in copy.iterdir():
            entry.rename(target / entry.name)
    for link, dest in (("bin/microsandbox", "msb"), ("lib/libkrunfw.so.5", "libkrunfw.so.5.6.1"),
                       ("lib/libkrunfw.so", "libkrunfw.so.5")):
        if not os.path.lexists(target / link):
            (target / link).symlink_to(dest)
    retained = Path(tempfile.mkdtemp(dir=source.parent, prefix=".microsandbox.old-")) / "home"
    source.rename(retained)
    try:
        source.symlink_to(target, target_is_directory=True)
        require_idle(target, source)
        if inventory(source) != before:
            raise ValueError("VM inventory changed after migration")
    except BaseException:
        if source.is_symlink() and source.readlink() == target:
            source.unlink()
        if not os.path.lexists(source):
            retained.rename(source)
        raise
    if keep_source or manifest(retained) != copied:
        print(f"WARNING: Original may contain credentials. Review retained files in {retained}",
              file=sys.stderr)
    else:
        shutil.rmtree(retained)
        retained.parent.rmdir()
    print("Verified storage contents and VM inventory")


if __name__ == "__main__":
    try:
        migrate(Path("/home/sandbox/.microsandbox"), Path("/data/agent-sandbox/msb"),
                keep_source=sys.argv[1:] == ["--keep-source"])
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(f"Storage migration failed: {error}")
