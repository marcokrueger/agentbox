#!/bin/bash
# Install or upgrade just the known Agentbox block in the host unlock-data script.
set -euo pipefail
cd "$(dirname "$0")"
u=/usr/local/sbin/unlock-data
action=${1:-install}
if [[ ! -e $u ]]; then
  [[ $action == remove ]] && exit 0
  python3 -I installation.py boot "${AGENTBOX_OPERATOR:-${SUDO_USER:-}}"
  unit=agentbox-after-mount.service
  sed "s/SANDBOX_UID/$(id -u sandbox)/g" "$unit" > "/etc/systemd/system/$unit"
  chmod 644 "/etc/systemd/system/$unit"
  systemctl daemon-reload
  systemctl enable "$unit"
  echo "Autostart installed for systemd data.mount"
  exit 0
fi
[[ -f $u && ! -L $u ]] || { echo "Refusing unexpected unlock-data path" >&2; exit 1; }
tmp=$(mktemp "$u.XXXXXXXX")
trap 'rm -f -- "$tmp"' EXIT
cp -p "$u" "$tmp"
python3 -I - "$tmp" unlock-data-block.txt "$action" <<'PY'
from pathlib import Path
import re
import sys
path, block = map(Path, sys.argv[1:3])
s, new = path.read_text(), block.read_text()
current = new.replace('        ok+=("sandboxes: autostart service active")', '        ok+=("sandboxes: autostart service active, configured list: $(tr \'\\n\' \' \' < "$MNT/agent-sandbox/autostart" 2>/dev/null)")')
previous_re = re.escape(
    current.replace('autostart service active, configured list:', 'started autostart list:')
).replace(re.escape('_UID=$(id -u sandbox)'), r'_UID=[0-9]+')
old_re = re.escape(
    current.replace('autostart service active, configured list:', 'started autostart list:')
           .replace('/usr/local/lib/agentbox-guard', '/usr/bin/systemctl is-active -q sandbox-guard.service')
           .replace('sandbox guard inactive or missing', 'sandbox-guard.service not active')
).replace(re.escape('_UID=$(id -u sandbox)'), r'_UID=[0-9]+')
if sys.argv[3] == 'remove':
    for pattern in (re.escape(new), re.escape(current), previous_re, old_re):
        if len(re.findall(pattern, s)) == 1:
            path.write_text(re.sub(pattern, '', s, count=1))
            break
    else:
        if 'agent sandboxes (microsandbox)' in s:
            sys.exit('Unrecognized unlock-data hook. Refusing to overwrite local changes.')
    sys.exit(0)
if new in s:
    sys.exit(0)
for pattern in (re.escape(current), previous_re, old_re):
    if len(re.findall(pattern, s)) == 1:
        s = re.sub(pattern, lambda _: new, s, count=1)
        break
else:
    if 'agent sandboxes (microsandbox)' not in s and s.count('echo; for m in "${ok[@]}"') == 1:
        anchor = 'echo; for m in "${ok[@]}"'
        s = s.replace(anchor, new + anchor)
    else:
        sys.exit('Unrecognized unlock-data hook. Refusing to overwrite local changes.')
path.write_text(s)
PY
bash -n "$tmp"
if ! cmp -s "$u" "$tmp"; then
  cp -p "$u" "$u.bak-$(date +%Y%m%d%H%M%S)"
  mv -T "$tmp" "$u"
fi
