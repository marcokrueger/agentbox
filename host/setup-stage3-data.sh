#!/bin/bash
# Stage 3: move microsandbox storage to the encrypted /data volume and hook it into unlock-data.
#   sudo bash host/setup-stage3-data.sh
# Changes:
#  - /data/agent-sandbox/{msb (sandbox, 700, includes autostart), templates (operator)}
#  - ~sandbox/.microsandbox -> symlink to /data/agent-sandbox/msb (old dir kept as .microsandbox.old-*)
#  - /usr/local/sbin/unlock-data: one block added before the summary (backup kept next to it)
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
OPERATOR=${AGENTBOX_OPERATOR:-${SUDO_USER:-}}
[[ $OPERATOR =~ ^[a-z_][a-z0-9_-]{0,31}$ && $OPERATOR != root && $OPERATOR != sandbox ]] &&
  OP_GROUP=$(id -gn "$OPERATOR" 2>/dev/null) ||
  { echo "Run with sudo as the operator user or set AGENTBOX_OPERATOR=USER" >&2; exit 1; }
SRC=$(cd "$(dirname "$0")" && pwd); D=/data/agent-sandbox; OLD=/home/sandbox/.microsandbox
mountpoint -q /data || { echo "/data is not mounted - run unlock-data first"; exit 1; }
if [ ! -L "$OLD" ] && runuser -u sandbox -- "$OLD/bin/msb" ls 2>/dev/null | grep running >/dev/null; then
  echo "ABORT: sandboxes are running"; exit 1; fi

install -d -m 755 -o root    -g root    "$D"
install -d -m 700 -o sandbox -g sandbox "$D/msb" "$D/msb/bin" "$D/msb/lib"
install -d -m 755 -o "$OPERATOR" -g "$OP_GROUP" "$D/templates"

if [ ! -L "$OLD" ]; then
  install -m 755 -o sandbox -g sandbox "$OLD/bin/msb" "$D/msb/bin/msb"
  install -m 644 -o sandbox -g sandbox "$OLD/lib/libkrunfw.so.5.6.1" "$D/msb/lib/libkrunfw.so.5.6.1"
  ( cd "$D/msb" && sha256sum -c --quiet - <<SUMS
961758fc374ebf20973ccef68245beb7f06f87bc553027e2103e50d51fc73637  bin/msb
2b7ac057570c7b83ea418ddb88e5b6f1767427c3bf341837cc47123fdc83e161  lib/libkrunfw.so.5.6.1
SUMS
  ) || { echo "hash mismatch - aborting"; exit 1; }
  runuser -u sandbox -- ln -sf msb "$D/msb/bin/microsandbox"
  runuser -u sandbox -- ln -sf libkrunfw.so.5.6.1 "$D/msb/lib/libkrunfw.so.5"
  runuser -u sandbox -- ln -sf libkrunfw.so.5 "$D/msb/lib/libkrunfw.so"
  mv "$OLD" "$OLD.old-$(date +%Y%m%d%H%M%S)"
  ln -s "$D/msb" "$OLD"; chown -h sandbox:sandbox "$OLD"
fi

bash "$SRC/install-autostart.sh"
bash "$SRC/install-unlock-hook.sh"
echo "--- result"; ls -la "$D" "$OLD"; runuser -u sandbox -- "$OLD/bin/msb" --version
echo "Stage 3 done."
