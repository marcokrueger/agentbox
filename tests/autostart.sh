#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export tmp
touch "$tmp/list"
sed "s|^DNS=.*|DNS=$tmp/dns|;s|^BASE=.*|BASE=$PWD|;s|^CURRENT=.*|CURRENT=$tmp/current|;s|^AUTOSTART=.*|AUTOSTART=$tmp/list|" "${1:-bin/agentbox}" > "$tmp/agentbox"
sudo() {
  if [[ $* == "-n /usr/local/lib/agentbox-guard" ]]; then
    [[ ! -e $tmp/no-guard ]]
    return
  fi
  [[ $1 == -n && $2 == -u && $3 == sandbox && $4 == -H ]] || return 1
  shift 4
  if [[ $1 == env && $2 == MSB_BACKEND=local ]]; then shift 2; fi
  case $1 in
    */msb)
      shift
      echo "$*" >> "$tmp/calls"
      case $1 in
        inspect) test -f "$tmp/created" || return 1
                 echo '{"status":"Running","config":{"mounts":[],"labels":{}},"active_config":null}';;
        create) touch "$tmp/created";;
        exec) [[ "$*" != *"test -d "* && "$*" != *"git clone -q -- https://github.com/org/private"* ]];;
      esac ;;
    python3) [[ ! -e $tmp/fail ]] && command "$@" ;;
    test|mkdir|touch|cat|tee|grep)
      [[ ${!#} == "$tmp"* ]] || return 1
      if [[ $1 == cat && -f $tmp/fail ]]; then return 2; fi
      command "$@" ;;
    *) return 1 ;;
  esac
}
nproc() { echo "${cpu_count:-8}"; }
export -f sudo nproc
box() { bash "$tmp/agentbox" "$@" </dev/null; }
for url in https://github.com/{,org/.,org/../,org/.git,org/..git,org/...git} \
           https://token@github.com/org/private git@github.com:org/.. ssh://git@github.com/org/.; do
  if box new demo --repo "$url" > "$tmp/info" 2>&1; then exit 1; fi
  if box clone demo "$url" > "$tmp/info" 2>&1; then exit 1; fi
  [[ ! -e $tmp/calls ]]
done
AGENTBOX_SSH_HOST=myhost box new demo --repo https://github.com/octocat/Hello-World/ --autostart no > "$tmp/info"
grep -q 'Host myhost-sandbox' "$tmp/info"
grep -q 'HostName myhost' "$tmp/info"
grep -q 'git clone -q -- https://github.com/octocat/Hello-World /home/agent/Hello-World$' "$tmp/calls"
if grep -Eq 'ssh-keyscan|known_hosts|ssh-keygen' "$tmp/calls"; then exit 1; fi
if box clone demo https://github.com/org/private.git/ 2>"$tmp/private"; then exit 1; fi
grep -q 'https://github.com/org/private/settings/keys/new' "$tmp/private"
grep -q 'git clone -q -- https://github.com/org/private.git /home/agent/private$' "$tmp/calls"
box clone demo git@github.com:org/repo.git/
grep -q 'git clone -q -- git@github.com:org/repo.git /home/agent/repo$' "$tmp/calls"
[[ $(grep -c 'github.com ssh-ed25519 ' "$tmp/calls") == 2 ]]
if grep -q 'ssh-keyscan' "$tmp/calls"; then exit 1; fi
sed -n 's/^GITHUB_HOST_KEY="\(.*\)"$/\1/p' bin/agentbox > "$tmp/github"
[[ $(ssh-keygen -lf "$tmp/github") == *'SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU'* ]]
grep -q 'ssh demo.sbx' "$tmp/info"
grep -q 'agy ' "$tmp/info"
grep -q -- '--from-snapshot tmpl-ubuntu-dev --name demo' "$tmp/calls"
for action in start stop; do
  if box "$action" demo extra; then exit 1; fi
done
if box autostart demo on extra; then exit 1; fi
box run demo
grep -qx 'exec demo -- runuser -u agent -- bash -l' "$tmp/calls"
touch "$tmp/no-guard"
for action in start root run secure-path install-antigravity; do
  if box "$action" demo; then exit 1; fi
done
if box clone demo https://example.com/demo; then exit 1; fi
box stop demo
rm "$tmp/no-guard"
box secure-path demo
grep -q "Agentbox CLI wrapper" "$tmp/calls"
box install-antigravity demo
grep -q 'exec demo --no-stdin -- runuser -u agent -- bash -c' "$tmp/calls"
grep -q 'exec demo --no-stdin -- runuser -u agent -- /usr/local/bin/agy --version' "$tmp/calls"
[[ ! -s $tmp/list ]]
for name in demo another demo; do box autostart "$name" on; done
[[ $(cat "$tmp/list") == $'another\ndemo' ]]
box autostart another off
[[ $(cat "$tmp/list") == demo ]]
touch "$tmp/fail"
if box autostart demo off; then exit 1; fi
[[ $(cat "$tmp/list") == demo ]]
rm "$tmp/fail"
box autostart demo off
[[ ! -s $tmp/list ]]
box autostart demo on
if bash "$tmp/agentbox" delete demo <<< other; then exit 1; fi
[[ $(cat "$tmp/list") == demo ]]
if grep -qx 'rm demo' "$tmp/calls"; then exit 1; fi
bash "$tmp/agentbox" delete demo <<< demo
grep -qx 'rm demo' "$tmp/calls"
[[ ! -s $tmp/list ]]
rm "$tmp/created"
echo tmpl-ubuntu-dev-v2 > "$tmp/current"
echo 1.1.1.1 > "$tmp/dns"
cpu_count=2 box new upgraded --no-clone --autostart no > "$tmp/info"
grep -q -- '--from-snapshot tmpl-ubuntu-dev-v2 --name upgraded' "$tmp/calls"
grep -q 'upgraded --cpus 1 ' "$tmp/calls"
grep -q -- '--dns-nameserver 1.1.1.1' "$tmp/calls"
echo PASS
