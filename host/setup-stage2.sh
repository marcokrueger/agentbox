#!/bin/bash
# Stage 2: remote access through host sshd, locked to the SSH gate.
#   sudo bash host/setup-stage2.sh /path/to/client_key.pub
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
OPERATOR=${AGENTBOX_OPERATOR:-${SUDO_USER:-}}
[[ $OPERATOR =~ ^[a-z_][a-z0-9_-]{0,31}$ && $OPERATOR != root && $OPERATOR != sandbox ]] &&
  id -u "$OPERATOR" >/dev/null 2>&1 ||
  { echo "Run with sudo as the operator user or set AGENTBOX_OPERATOR=USER" >&2; exit 1; }
[[ $# == 1 ]] || { echo "Usage: setup-stage2.sh KEY.pub | --revoke" >&2; exit 1; }
KEY=$1
SRC=$(cd "$(dirname "$0")" && pwd)
python3 -I "$SRC/installation.py" ssh "$OPERATOR"
if [[ $KEY == --revoke ]]; then
  runuser -u sandbox -- python3 -I - --revoke < "$SRC/ssh-keys.py"
  echo "Revoked both SSH key lists. Existing sessions remain open."
  exit 0
fi
# Accept exactly one bare public key. Discard blank lines and comments
# before constructing the single restricted authorized_keys record.
key=$(awk 'NF { n++; print $1, $2 } END { if (n != 1) exit 1 }' "$KEY") &&
  [[ $key =~ ^(ssh-ed25519|ecdsa-sha2-nistp(256|384|521)|ssh-rsa)\  ]] &&
  ssh-keygen -lf - <<< "$key" >/dev/null ||
  { echo "Expected one bare SSH public key: $KEY" >&2; exit 1; }

conf=/etc/ssh/sshd_config.d/20-agent-sandbox.conf
work=$(mktemp -d "$(dirname "$conf")/.agentbox.XXXXXXXX")
restore=0
reloaded=0
cleanup() {
  if (( restore )); then
    if [[ -e $work/previous ]]; then mv -fT "$work/previous" "$conf"
    else rm -f -- "$conf"; fi
    if (( reloaded )); then sshd -t && systemctl reload ssh; fi
    echo "Restored previous SSH configuration" >&2
  fi
  rm -rf -- "$work"
}
trap cleanup EXIT
[[ ! -L $conf ]] || { echo "Refusing to replace SSH config symlink" >&2; exit 1; }
if [[ -f $conf ]]; then cp -p "$conf" "$work/previous"; fi
install -m 644 "$SRC/20-agent-sandbox.conf" "$work/candidate"
restore=1
mv -T "$work/candidate" "$conf"
sshd -t
# AllowUsers can appear more than once. Require an exact operator entry
# in the effective configuration, including Match rules for the operator.
sshd -T -C "user=$OPERATOR,host=x,addr=100.64.0.1" | awk -v op="$OPERATOR" '
  $1 == "allowusers" { for (i=2; i<=NF; i++) if ($i==op) allowed=1 }
  END { exit !allowed }
' || { echo "Cannot confirm AllowUsers $OPERATOR. Refusing to reload sshd." >&2; exit 1; }
effective=$(sshd -T -C user=sandbox,host=x,addr=100.64.0.1)
for setting in 'forcecommand /usr/local/bin/msb-ssh-gate' 'permittty no' \
               'allowtcpforwarding no' 'authenticationmethods publickey'; do
  grep -Fxq "$setting" <<< "$effective" ||
    { echo "Missing SSH restriction for sandbox: $setting" >&2; exit 1; }
done

install -D -m 755 -o root -g root "$SRC/agentbox-folders" /usr/local/lib/agentbox-folders
install -m 755 -o root -g root "$SRC/msb-ssh-gate" /usr/local/bin/msb-ssh-gate
systemctl reload ssh
reloaded=1
runuser -u sandbox -- python3 -I - "$key" < "$SRC/ssh-keys.py"
restore=0
echo "Stage 2 done. Both SSH key lists replaced (existing sessions untouched)."
