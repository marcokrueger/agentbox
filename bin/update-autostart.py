"""Run as sandbox via stdin so sandbox needs no access to the checkout."""
import fcntl
import os
from pathlib import Path
import sys
import tempfile


def update(path, name, mode):
    # Lock a stable inode across replacement, including the read and merge.
    with path.with_suffix(".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        entries = set(filter(None, path.read_text().splitlines()))
        if mode == "on":
            entries.add(name)
        elif mode == "off":
            entries.discard(name)
        else:
            raise ValueError("expected on or off")
        with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".autostart-",
                                         mode="w", delete=False) as tmp:
            try:
                tmp.writelines(f"{entry}\n" for entry in sorted(entries))
                tmp.flush()
                os.fsync(tmp.fileno())
                os.replace(tmp.name, path)
            finally:
                Path(tmp.name).unlink(missing_ok=True)


if __name__ == "__main__":
    try:
        update(Path(sys.argv[1]), *sys.argv[2:])
    except FileNotFoundError:
        sys.exit("Missing autostart list. Unlock /data and run sudo bash host/setup-folders.sh")
    except (OSError, ValueError) as error:
        sys.exit(f"Cannot update autostart: {error}")
