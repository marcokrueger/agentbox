#!/bin/bash
# Remove ALL host changes of the microsandbox setup:  sudo bash host/rollback.sh
# WARNING: deletes /home/sandbox and /data/agent-sandbox (all sandboxes, disks, template, agent logins).
set -euo pipefail
SRC=$(cd "$(dirname "$0")" && pwd)
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
read -r -p "Type DELETE to remove user 'sandbox', its home and all sandboxes: " a; [ "$a" = DELETE ] || exit 1
loginctl disable-linger sandbox 2>/dev/null || true
pkill -u sandbox 2>/dev/null || true; sleep 2; pkill -9 -u sandbox 2>/dev/null || true
userdel -r sandbox 2>/dev/null || true
OPERATOR=${AGENTBOX_OPERATOR:-${SUDO_USER:-}}
rm -f /etc/sudoers.d/agentbox-sandbox /etc/sudoers.d/agentbox-guard /usr/local/lib/agentbox-guard
if [[ $OPERATOR =~ ^[a-z_][a-z0-9_-]{0,31}$ && $OPERATOR != root && $OPERATOR != sandbox ]]; then
  rm -f "/etc/sudoers.d/${OPERATOR}-sandbox"
fi
# stage 3: sandbox storage on /data + unlock-data block
if mountpoint -q /data; then
  rm -rf /data/agent-sandbox
else
  echo "WARNING: /data is not mounted. Any encrypted /data/agent-sandbox storage remains, including VM credentials." >&2
fi
U=/usr/local/sbin/unlock-data
if [[ -f $U ]] && grep -q 'agent sandboxes (microsandbox)' "$U"; then
  tmp=$(mktemp "$U.rollback.XXXXXXXX")
  trap 'rm -f -- "$tmp"' EXIT
  cp -p "$U" "$tmp"
  python3 -I - "$tmp" "$SRC/unlock-data-block.txt" <<'PY'
from pathlib import Path
import re
import sys
p, blk_path = map(Path, sys.argv[1:])
s, new = p.read_text(), blk_path.read_text()
current = new.replace(
    '        ok+=("sandboxes: autostart service active")',
    '        ok+=("sandboxes: autostart service active, configured list: $(tr \'\\n\' \' \' < "$MNT/agent-sandbox/autostart" 2>/dev/null)")',
)
previous_re = re.escape(
    current.replace('autostart service active, configured list:', 'started autostart list:')
).replace(re.escape('_UID=$(id -u sandbox)'), r'_UID=[0-9]+')
old_re = re.escape(
    current.replace('autostart service active, configured list:', 'started autostart list:')
           .replace('/usr/local/lib/agentbox-guard', '/usr/bin/systemctl is-active -q sandbox-guard.service')
           .replace('sandbox guard inactive or missing', 'sandbox-guard.service not active')
).replace(re.escape('_UID=$(id -u sandbox)'), r'_UID=[0-9]+')
for pattern in (re.escape(new), re.escape(current), previous_re, old_re):
    updated, count = re.subn(pattern, '', s, count=1)
    if count:
        p.write_text(updated)
        sys.exit(0)
print("unlock-data block differs from known versions - remove it by hand", file=sys.stderr)
PY
  bash -n "$tmp"
  if ! cmp -s "$U" "$tmp"; then
    cp -p "$U" "$U.bak-rollback-$(date +%Y%m%d%H%M%S)"
    mv -T "$tmp" "$U"
  fi
fi
systemctl disable --now sandbox-guard.service 2>/dev/null || true
nft delete table inet sandbox_guard 2>/dev/null || true
rm -f /etc/systemd/system/sandbox-guard.service; rm -rf /etc/agent-sandbox; systemctl daemon-reload
if [ -f /etc/ssh/sshd_config.d/20-agent-sandbox.conf ]; then
  rm -f /etc/ssh/sshd_config.d/20-agent-sandbox.conf /usr/local/bin/msb-ssh-gate
  sshd -t && systemctl reload ssh
fi
rm -f /usr/local/lib/agentbox-folders
# /data/jobs contains operator-owned datasets. Leave it intact.
echo "rollback done"
