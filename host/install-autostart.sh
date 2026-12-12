#!/bin/bash
# Called by stage 3 and upgrades. Reload the user manager without starting VMs.
set -euo pipefail
cd "$(dirname "$0")/.."
# The legacy list was writable by sandbox but its parent was root-owned.
# Use the private directory so the list can be replaced atomically.
data=/data/agent-sandbox
list=$data/msb/autostart
[[ -d $data/msb && ! -L $data/msb ]] || { echo "Missing private msb directory" >&2; exit 1; }
if [[ -e $data/autostart || -L $data/autostart ]]; then
  [[ -f $data/autostart && ! -L $data/autostart && ! -e $list && ! -L $list ]] ||
    { echo "Conflicting autostart files. Check $data/autostart and $list" >&2; exit 1; }
  mv -T "$data/autostart" "$list"
fi
runuser -u sandbox -- bash -ec '
  umask 077
  [[ ! -L $1 && ( ! -e $1 || -f $1 ) ]]
  touch "$1"
  chmod 600 "$1"
' bash "$list"
install -D -m 755 -o root -g root host/agentbox-folders /usr/local/lib/agentbox-folders
# Write as sandbox, since the destination directories are user-controlled.
runuser -u sandbox -- install -D -m 755 /dev/stdin /home/sandbox/.local/bin/agentbox-autostart \
  < sandbox-user/agentbox-autostart
runuser -u sandbox -- install -D -m 644 /dev/stdin /home/sandbox/.config/systemd/user/agentbox-autostart.service \
  < sandbox-user/agentbox-autostart.service
systemctl --user -M sandbox@ daemon-reload
state=$(systemctl --user -M sandbox@ show -p LoadState --value agentbox-autostart.service)
[[ $state == loaded ]] || { echo "Autostart unit failed to load ($state)" >&2; exit 1; }
echo "agentbox-autostart.service loaded for sandbox"
