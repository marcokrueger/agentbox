#!/bin/bash
# Cross the Bash/Python and PTY boundaries with an isolated fake host.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export tmp HOME="$tmp" PATH="$tmp/bin:$PATH"
mkdir -p "$tmp/bin" "$tmp/msb/bin"
ln -s "$PWD/host" "$tmp/host"
for file in agentbox agentbox-backup; do
  sed "s|/home/sandbox/.microsandbox|$tmp/msb|g;s|^AUTOSTART=.*|AUTOSTART=$tmp/list|" "bin/$file" > "$tmp/bin/$file"
done
cp bin/update-autostart.py "$tmp/bin/"
cat > "$tmp/bin/sudo" <<'STUB'
#!/bin/bash
if [[ $* == '-n /usr/local/lib/agentbox-guard' ]]; then exit 0; fi
[[ $1 == -n && $2 == -u && $3 == sandbox && $4 == -H ]] || exit 1
shift 4
exec "$@"
STUB
cat > "$tmp/msb/bin/msb" <<'STUB'
#!/bin/bash
set -eu
[[ $MSB_BACKEND == local ]]
echo "$*" >> "$tmp/calls"
case "$1" in
  inspect) printf '{"name":"demo","created_at":"2026-01-02","status":"%s","config":{"mounts":[],"labels":{}},"active_config":null}\n' "$(cat "$tmp/state")" ;;
  stop) echo Stopped > "$tmp/state" ;;
  start) echo Running > "$tmp/state" ;;
  snapshot)
    case $2 in
      inspect) exit 1 ;;
      create) : ;;
      export) echo 'private fixture' > "${!#}" ;;
      *) exit 2 ;;
    esac ;;
  exec)
    if [[ $* == *'test -d '* || $* == *'test -f '* || $* == *'git clone -q -- https://'* ]]; then exit 1; fi ;;
  *) exit 2 ;;
esac
STUB
chmod +x "$tmp"/bin/{sudo,agentbox} "$tmp/msb/bin/msb"
echo Running > "$tmp/state"
agentbox backup demo "$tmp/archives"
[[ $(cat "$tmp/state") == Running && $(stat -c %a "$tmp"/archives/*.msb) == 600 ]]
(cd "$tmp/archives" && sha256sum -c ./*.sha256)
if compgen -G "$tmp/msb/backup.*" >/dev/null; then exit 1; fi
printf '\n' | script -qec 'agentbox clone demo https://github.com/org/private/' /dev/null > "$tmp/tty"
grep -q 'ssh-keygen .* -C agentbox-deploy -f ' "$tmp/calls"
grep -q 'git clone -q -- git@github.com:org/private.git /home/agent/private$' "$tmp/calls"
grep -q 'git -C /home/agent/private config core.sshCommand' "$tmp/calls"
script -qec 'agentbox run demo' /dev/null </dev/null
grep -qx 'exec -t demo -- runuser -u agent -- bash -l' "$tmp/calls"
agentbox root demo id
grep -qx 'exec demo -- env PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin id' "$tmp/calls"
: > "$tmp/list"
before=$(stat -c %i "$tmp/list")
agentbox autostart demo on
[[ $(stat -c %i "$tmp/list") != "$before" && $(stat -c %a "$tmp/list") == 600 ]]
for name in one two three four five; do
  python3 -I bin/update-autostart.py "$tmp/list" "$name" on &
done
wait
[[ $(wc -l < "$tmp/list") == 6 ]]
echo PASS
