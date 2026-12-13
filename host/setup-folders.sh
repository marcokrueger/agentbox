#!/bin/bash
# Upgrade existing host entry points without replacing SSH keys or restarting VMs.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $EUID == 0 ]] || { echo 'Run with sudo' >&2; exit 1; }
OPERATOR=${AGENTBOX_OPERATOR:-${SUDO_USER:-}}
[[ $OPERATOR =~ ^[a-z_][a-z0-9_-]{0,31}$ && $OPERATOR != root && $OPERATOR != sandbox ]] &&
  id -u "$OPERATOR" >/dev/null 2>&1 ||
  { echo 'Run with sudo as the operator user or set AGENTBOX_OPERATOR=USER' >&2; exit 1; }
mountpoint -q /data || { echo 'Run unlock-data first' >&2; exit 1; }
if [[ $# == 1 && $1 == --register-existing ]]; then
  python3 -I host/installation.py register "$OPERATOR"
elif (( $# )); then
  echo 'Usage: setup-folders.sh [--register-existing]' >&2; exit 1
fi
python3 -I host/installation.py folders "$OPERATOR"
AGENTBOX_OPERATOR="$OPERATOR" bash host/install-guard-check.sh
/usr/local/lib/agentbox-guard
runuser -u "$OPERATOR" -- sudo -n /usr/local/lib/agentbox-guard
runuser -u sandbox -- sudo -n /usr/local/lib/agentbox-guard
if [[ ! -e /data/jobs ]]; then
  install -d -m 710 -o root -g sandbox /data/jobs
fi
bash host/install-autostart.sh
AGENTBOX_OPERATOR="$OPERATOR" bash host/install-unlock-hook.sh
install -D -m 644 -o root -g root host/agentbox-offline.yaml /etc/agent-sandbox/agentbox-offline.yaml
install -m 755 -o root -g root host/msb-ssh-gate /usr/local/bin/msb-ssh-gate
