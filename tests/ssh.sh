#!/bin/bash
# Exercise gate, key handling and SSH rollback without host changes.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export tmp
unset SSH_CLIENT
mkdir -p "$tmp"/{host,config,home/.microsandbox/bin}
cp host/{20-agent-sandbox.conf,msb-ssh-gate,agentbox-folders} "$tmp/host/"
sed "s|/home/sandbox/.microsandbox/bin/msb|$tmp/msb|g;s|/usr/local/lib/agentbox-folders|$PWD/host/agentbox-folders|" \
    host/msb-ssh-gate > "$tmp/gate"
cat > "$tmp/msb" <<'STUB'
#!/bin/bash
[[ $MSB_BACKEND == local ]] || exit 1
echo "$*" >> "$tmp/calls"
if [[ $1 == inspect ]]; then
  echo '{"config":{"mounts":[],"labels":{}},"active_config":null}'
fi
STUB
chmod +x "$tmp/msb"
logger() { echo "$*" >> "$tmp/log"; }
sudo() { [[ $* == '-n /usr/local/lib/agentbox-guard' ]]; }
export -f logger sudo
gate() { SSH_ORIGINAL_COMMAND="$1" bash "$tmp/gate"; }
for bad in 'serve a' 'serve ab-' 'serve tmpl-build-v2.sbx' 'serve tmpl-x' 'serve Bad' \
           'serve bad.sbx.sbx' 'serve ab extra' 'serve ab;true' "serve a$(printf '%030d' 0)"; do
  if gate "$bad" 2>/dev/null; then exit 1; fi
done
[[ ! -e $tmp/calls ]]
gate 'serve ab.sbx'
SSH_CLIENT='100.64.0.2 42 22' gate 'serve team-1'
gate list
grep -qx 'ssh serve ab --stdio --no-inactivity-timeout' "$tmp/calls"
grep -qx 'ssh serve team-1 --stdio --no-inactivity-timeout' "$tmp/calls"
grep -qx ls "$tmp/calls"
grep -q 'serve ab from unknown$' "$tmp/log"
grep -q 'serve team-1 from 100.64.0.2$' "$tmp/log"

# Redirect every installation destination, leave the forced command literal.
sed -e 's/$(id -u)/0/' -e "s|/etc/ssh/sshd_config.d|$tmp/config|" \
    -e "s|cd /home/sandbox|cd $tmp/home|" -e "s|^install .*agentbox-folders$|:|" \
    -e "s|^install .*msb-ssh-gate$|:|" host/setup-stage2.sh > "$tmp/host/setup"
conf=$tmp/config/20-agent-sandbox.conf
auth=$tmp/home/.ssh/authorized_keys
ssh-keygen -q -t ed25519 -N '' -f "$tmp/key"
printf '\n  %s\n\n' "$(cat "$tmp/key.pub")" > "$tmp/padded"
cat "$tmp/key.pub" "$tmp/key.pub" > "$tmp/two"
sshd() {
  case $* in
    -t) [[ ! -e $tmp/bad ]] ;;
    *user=operator,*) echo 'allowusers sandbox operator2'
      if [[ ! -e $tmp/deny ]]; then echo 'allowusers operator'; fi ;;
    *user=sandbox,*) printf '%s\n' 'forcecommand /usr/local/bin/msb-ssh-gate' 'permittty no' 'allowtcpforwarding no'
      if [[ ! -e $tmp/unrestricted ]]; then echo 'authenticationmethods publickey'; fi ;;
    *) return 2 ;;
  esac
}
id() { [[ $1 == -u && $2 == operator ]] && echo 1000 || return 1; }
systemctl() { [[ $* == 'reload ssh' ]] && touch "$tmp/reload"; }
runuser() { [[ $1 == -u && $2 == sandbox && $3 == -- ]] || return 1; shift 3; "$@"; }
export -f sshd id systemctl runuser
cat > "$tmp/home/.microsandbox/bin/msb" <<'STUB'
#!/bin/bash
[[ $MSB_BACKEND == local && $1 == ssh && $2 == authorize && $3 == --file ]] || exit 1
cp "$4" "$tmp/inner"
STUB
chmod +x "$tmp/home/.microsandbox/bin/msb"
setup() { AGENTBOX_OPERATOR=operator bash "$tmp/host/setup" "$tmp/$1"; }
for badop in '' root sandbox 'bad user' missing; do
  if AGENTBOX_OPERATOR="$badop" SUDO_USER="" bash "$tmp/host/setup" "$tmp/padded" 2>/dev/null; then exit 1; fi
done
if setup two; then exit 1; fi
touch "$tmp/bad"
if setup padded; then exit 1; fi
[[ ! -e $conf && ! -e $tmp/reload ]]
echo prior > "$conf"
for issue in bad deny unrestricted; do
  touch "$tmp/$issue"
  if setup padded; then exit 1; fi
  [[ $(cat "$conf") == prior && ! -e $tmp/reload && ! -e $auth ]]
  rm "$tmp/$issue"
done
setup padded
key=$(awk '{print $1, $2}' "$tmp/key.pub")
[[ $(cat "$tmp/inner") == "$key" && -e $tmp/reload ]]
[[ $(wc -l < "$auth") == 1 && $(stat -c %a "$auth") == 600 ]]
grep -Fxq "restrict,command=\"/usr/local/bin/msb-ssh-gate\" $key" "$auth"
echo PASS
