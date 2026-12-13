#!/bin/bash
# Roll back only a recorded installation belonging to the current operator.
set -euo pipefail
SRC=$(cd "$(dirname "$0")" && pwd)
[[ $EUID == 0 ]] || { echo "run with sudo"; exit 1; }
OPERATOR=${AGENTBOX_OPERATOR:-${SUDO_USER:-}}
plan=$(python3 -I "$SRC/installation.py" rollback "$OPERATOR")
echo "This removes the registered sandbox account, its home and any registered VM storage."
read -r -p "Type DELETE to confirm: " answer
[[ $answer == DELETE ]] || exit 1
[[ $(python3 -I "$SRC/installation.py" rollback "$OPERATOR") == "$plan" ]] || exit 1
mapfile -t items <<< "$plan"
managed() { grep -Fxq "$1" <<< "$plan"; }
bash "$SRC/install-unlock-hook.sh" remove
if managed /etc/systemd/system/agentbox-after-mount.service && [[ -f /etc/systemd/system/agentbox-after-mount.service ]]; then
  systemctl disable --now agentbox-after-mount.service
fi
loginctl disable-linger sandbox
pkill -u sandbox 2>/dev/null || true
sleep 2
pkill -9 -u sandbox 2>/dev/null || true
userdel -r sandbox
if [[ ${items[0]} == storage ]]; then
  mountpoint -q /data || { echo "Storage retained because /data was unmounted" >&2; exit 1; }
  rm -rf --one-file-system -- /data/agent-sandbox
fi
if [[ -f /etc/systemd/system/sandbox-guard.service ]]; then
  systemctl disable --now sandbox-guard.service
  nft delete table inet sandbox_guard 2>/dev/null || true
fi
rm -f -- "${items[@]:1}"
systemctl daemon-reload
if managed /etc/ssh/sshd_config.d/20-agent-sandbox.conf; then
  sshd -t
  systemctl reload ssh
fi
# Retain operator-provided files (including public-dns) and /data/jobs.
rmdir /etc/agent-sandbox 2>/dev/null || true
rm -f /var/lib/agentbox/installation.json
echo "rollback done"
