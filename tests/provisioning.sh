#!/bin/bash
# Test the installed unit and real list processing with a temporary home and fake msb.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export tmp
mkdir -p "$tmp/host" "$tmp/sandbox-user" "$tmp/home/.microsandbox/bin"
cp host/agentbox-folders host/unlock-data-block.txt "$tmp/host/"
cp sandbox-user/agentbox-autostart.service "$tmp/sandbox-user/"
mkdir -p "$tmp/data/msb"
echo demo > "$tmp/data/autostart"
sed "s|/data/agent-sandbox/msb/autostart|$tmp/list|;s|/usr/local/lib/agentbox-folders|$tmp/policy|" \
  sandbox-user/agentbox-autostart > "$tmp/sandbox-user/agentbox-autostart"
sed "s|^data=.*|data=$tmp/data|;s|/home/sandbox/|$tmp/home/|g;s|/usr/local/lib/agentbox-folders|$tmp/policy|;s|-o root -g root ||" \
  host/install-autostart.sh > "$tmp/host/install-autostart.sh"
runuser() {
  [[ $1 == -u && $2 == sandbox && $3 == -- ]] || return 1
  shift 3
  "$@"
}
systemctl() {
  if [[ $* == '--user -M sandbox@ show -p LoadState --value agentbox-autostart.service' ]]; then
    echo "${unit_state:-loaded}"
    return
  fi
  [[ $* == '--user -M sandbox@ daemon-reload' ]] || return 1
  echo reload >> "$tmp/reloads"
}
sudo() { [[ $* == '-n /usr/local/lib/agentbox-guard' ]]; }
export -f runuser systemctl sudo
for script in host/setup-stage3-data.sh host/setup-folders.sh; do
  grep -q 'install-autostart.sh' "$script"
  (cd / && bash "$tmp/host/install-autostart.sh")
done
[[ ! -e $tmp/data/autostart && $(cat "$tmp/data/msb/autostart") == demo ]]
[[ $(stat -c %a "$tmp/data/msb/autostart") == 600 ]]
[[ $(wc -l < "$tmp/reloads") == 2 ]]
if unit_state=not-found bash "$tmp/host/install-autostart.sh"; then exit 1; fi
helper=$tmp/home/.local/bin/agentbox-autostart
unit=$tmp/home/.config/systemd/user/agentbox-autostart.service
[[ $(stat -c %a "$helper") == 755 && $(stat -c %a "$unit") == 644 ]]
cmp "$unit" sandbox-user/agentbox-autostart.service
cmp "$helper" "$tmp/sandbox-user/agentbox-autostart"
cat > "$tmp/home/.microsandbox/bin/msb" <<'STUB'
#!/bin/bash
echo "$*" >> "$tmp/calls"
case $1 in
  inspect)
    [[ $2 != missing ]] || exit 1
    state=Stopped
    if [[ $2 == live ]]; then state=Running; fi
    printf '{"name":"%s","status":"%s","config":{"mounts":[],"labels":{}},"active_config":null}\n' "$2" "$state" ;;
  start) [[ $2 != broken ]] ;;
  stop) [[ $2 == live ]] ;;
  *) exit 2 ;;
esac
STUB
chmod +x "$tmp/home/.microsandbox/bin/msb"
printf 'live\nbroken\nmissing\nlast' > "$tmp/list"
if HOME="$tmp/home" "$helper" start >"$tmp/out" 2>&1; then exit 1; fi
grep -q 'FAILED to start broken' "$tmp/out"
grep -q 'unverified sandbox missing' "$tmp/out"
[[ $(grep '^start ' "$tmp/calls") == $'start broken\nstart last' ]]
printf 'live\nlast' > "$tmp/list"
HOME="$tmp/home" "$helper" start
printf broken > "$tmp/list"
if HOME="$tmp/home" "$helper" start; then exit 1; fi
: > "$tmp/calls"
printf 'live\nlast\n' > "$tmp/list"
HOME="$tmp/home" "$helper" stop >"$tmp/stop-out"
grep -q 'already stopped last' "$tmp/stop-out"
grep -q 'stop succeeded for live' "$tmp/stop-out"
[[ $(grep '^stop ' "$tmp/calls") == 'stop live' ]]

# Install the hook once, rerun it, then check failure output for a different UID.
sed "s|^u=/usr/local/sbin/unlock-data|u=$tmp/unlock-data|" host/install-unlock-hook.sh > "$tmp/host/hook"
printf '%s\n' 'echo; for m in "${ok[@]}"; do echo "$m"; done' > "$tmp/unlock-data"
bash "$tmp/host/hook"
bash "$tmp/host/hook"
[[ $(grep -c 'agent sandboxes (microsandbox)' "$tmp/unlock-data") == 1 ]]
sed 's|/usr/local/lib/agentbox-guard|true|;s|/usr/bin/systemctl|false|' "$tmp/unlock-data" > "$tmp/simulate"
mkdir -p "$tmp/agent-sandbox/msb"
id() { if [[ $1 == -u ]]; then echo 1234; fi; }
export MNT=$tmp
fail=()
ok=()
# shellcheck disable=SC1091
source "$tmp/simulate"
[[ ${#fail[@]} == 1 && ${fail[0]} == *'_UID=1234 '* && ${#ok[@]} == 0 ]]

# Rollback removes the hook atomically and restores clean bash syntax.
sed -e 's|\[ "$(id -u)" = 0 \]|true|' \
    -e "s|^SRC=.*|SRC=$PWD/host|" \
    -e "s|^U=/usr/local/sbin/unlock-data|U=$tmp/unlock-data|" \
    -e 's|rm -rf /data/agent-sandbox|:|' \
    -e 's|rm -f .*/etc/sudoers.*|:|' \
    -e 's|rm -f /etc/systemd/.*|:|' \
    -e 's|rm -f /usr/local/lib/agentbox-folders|:|' \
    -e 's|if \[ -f /etc/ssh/.*|if false; then|' \
    -e 's|systemctl disable.*|:|' -e 's|nft delete.*|:|' -e 's|loginctl .*|:|' \
    -e 's|pkill .*|:|' -e 's|userdel .*|:|' -e 's|mountpoint -q /data|false|' \
    host/rollback.sh > "$tmp/host/rollback"
bash "$tmp/host/rollback" <<< DELETE >/dev/null 2>&1
if grep -q 'agent sandboxes (microsandbox)' "$tmp/unlock-data"; then exit 1; fi
grep -Fxq 'echo; for m in "${ok[@]}"; do echo "$m"; done' "$tmp/unlock-data"
echo PASS
