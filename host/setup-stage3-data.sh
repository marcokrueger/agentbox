#!/bin/bash
# Stage 3: move microsandbox storage to the encrypted /data volume and hook it into unlock-data.
#   sudo bash host/setup-stage3-data.sh
# Changes:
#  - /data/agent-sandbox/{msb (sandbox, 700, includes autostart), templates (operator)}
#  - ~sandbox/.microsandbox -> symlink to /data/agent-sandbox/msb (verified copy, optional --keep-source)
#  - autostart via unlock-data (backup kept) or a systemd data.mount dependency
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
OPERATOR=${AGENTBOX_OPERATOR:-${SUDO_USER:-}}
[[ $OPERATOR =~ ^[a-z_][a-z0-9_-]{0,31}$ && $OPERATOR != root && $OPERATOR != sandbox ]] &&
  OP_GROUP=$(id -gn "$OPERATOR" 2>/dev/null) ||
  { echo "Run with sudo as the operator user or set AGENTBOX_OPERATOR=USER" >&2; exit 1; }
SRC=$(cd "$(dirname "$0")" && pwd); D=/data/agent-sandbox; OLD=/home/sandbox/.microsandbox
mountpoint -q /data || { echo "/data is not mounted - run unlock-data first"; exit 1; }
[[ $# == 0 || ( $# == 1 && $1 == --keep-source ) ]] || { echo "Usage: setup-stage3-data.sh [--keep-source]" >&2; exit 1; }
python3 -I "$SRC/installation.py" storage "$OPERATOR"
if [[ ! -e $D/msb && ! -L $D/msb ]]; then
  install -d -m 700 -o sandbox -g sandbox "$D/msb"
fi
[[ ! -L $D/msb && $(stat -c '%U:%a' "$D/msb") == sandbox:700 ]] ||
  { echo "Refusing unexpected msb storage directory" >&2; exit 1; }
[[ ! -L $D/templates ]] || { echo "Refusing template directory symlink" >&2; exit 1; }
install -d -m 755 -o "$OPERATOR" -g "$OP_GROUP" "$D/templates"
runuser -u sandbox -- python3 -I - "$@" < "$SRC/migrate-storage.py"
bash "$SRC/install-autostart.sh"
AGENTBOX_OPERATOR="$OPERATOR" bash "$SRC/install-unlock-hook.sh"
echo "--- result"; ls -la "$D" "$OLD"; runuser -u sandbox -- "$OLD/bin/msb" --version
echo "Stage 3 done."
