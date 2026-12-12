#!/bin/bash
# Real policy, synthetic host directories, fake msb. No sudo, KVM or /data required.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
# Overlayfs can report separate device IDs for directories and files.
data=$(mktemp -d /dev/shm/agentbox.XXXXXXXX)
trap 'rm -rf "$tmp" "$data"' EXIT
export tmp
touch "$tmp/list"
umask 077
mkdir -p "$tmp"/{host,bin,sandbox-user} "$data"/jobs/video/{input,output}
src=$data/jobs/video/input
dst=$data/jobs/video/output
echo sample > "$src/file"
cp bin/update-autostart.py bin/agentbox-menu "$tmp/bin/"
mkdir "$tmp/guest"
cp guest/{agent-wrappers,firstboot}.sh "$tmp/guest/"
echo '# test worktree firstboot' >> "$tmp/guest/firstboot.sh"
cat > "$tmp/bin/sudo" <<'STUB'
#!/bin/bash
[[ ( $* == "-n /usr/local/lib/agentbox-guard" || $* == "-n $tmp/host/agentbox-guard" || $* == "-n $tmp/host/installed-guard" ) && ! -e $tmp/no-guard ]]
STUB
chmod +x "$tmp/bin/sudo"
export PATH="$tmp/bin:$PATH"
cp host/agentbox-offline.yaml host/agentbox-guard "$tmp/host/"
sed -e "s|^AUTOSTART=.*|AUTOSTART=$tmp/list|" \
    -e "s|^CURRENT=.*|CURRENT=$tmp/current|" \
    -e "s|^GUARD=.*|GUARD=$tmp/host/agentbox-guard|" \
    -e "s|^OFFLINE_CONFIG=.*|OFFLINE_CONFIG=$tmp/host/agentbox-offline.yaml|" \
    -e "s|/usr/local/lib/agentbox-folders|$tmp/host/agentbox-folders|g" \
    -e "s|/usr/local/bin/msb-ssh-gate|$tmp/host/msb-ssh-gate|g" \
    -e "s|/home/sandbox/.local/bin/agentbox-autostart|$tmp/sandbox-user/agentbox-autostart|g" \
    -e "s|/home/sandbox/.microsandbox/bin/msb|$tmp/msb|g" bin/agentbox > "$tmp/bin/agentbox"
sed -e "s|^DATA = .*|DATA = Path('$data')|" -e "s|^MSB = .*|MSB = '$tmp/msb'|" \
    -e 's/DATA.is_mount()/True/' host/agentbox-folders > "$tmp/host/agentbox-folders"
for file in host/msb-ssh-gate sandbox-user/agentbox-autostart; do
  sed -e "s|/usr/local/lib/agentbox-folders|$tmp/host/agentbox-folders|g" \
      -e "s|/home/sandbox/.microsandbox/bin/msb|$tmp/msb|g" \
      -e "s|^LIST=.*|LIST=$tmp/list; MSB=$tmp/msb|" "$file" > "$tmp/$file"
done
cat > "$tmp/msb" <<'PY'
#!/usr/bin/python3
import json, os, sys
from pathlib import Path
action, *args = sys.argv[1:]
base = Path(os.environ["tmp"])
state = base / "state"
with (base / "calls").open("a") as log:
    print(action, *args, file=log)
if action == "ls" and "--label" in args and state.exists():
    print("video-job")
if action in ("snapshot", "ls", "cp"):
    sys.exit(0)
if action == "create":
    policy = Path(args[args.index("--net-conf")+1]).read_text()
    assert "policy: none" in policy and "deny_response: false" in policy
    assert "--volume" not in args
    label = args[args.index("--label")+1].split("=")
    config = dict(labels=dict([label]), mounts=[], network=dict(ports=[], http=dict(deny_response=False), policy=dict(
        default_egress="deny", default_ingress="deny", rules=[])))
    record = dict(name="video-job", config=config, status="Running", active_config=config)
elif not state.exists():
    sys.exit(1)
else:
    record = json.loads(state.read_text())
    config = record["config"]
if action == "inspect":
    if (base / "responder").exists():
        config["network"]["http"]["deny_response"] = True
    if (base / "online").exists():
        config["network"]["policy"]["default_egress"] = "allow"
    if (base / "missing").exists():
        config["mounts"].pop()
    print(json.dumps(record))
    sys.exit(0)
if action == "stop":
    if (base / "fail-stop").exists():
        sys.exit(22)
    record.update(status="Stopped", active_config=None)
if action == "modify":
    assert record["status"] == "Stopped"
    for spec in args[2::2]:
        host, guest, flags = spec.split(":")
        options = dict(nodev=True, noexec=True, nosuid=True, readonly="ro" in flags,
                       override_uid=1001, override_gid=1002)
        assert flags.endswith("noexec,nodev,nosuid,uid=1001,gid=1002")
        quota = int(flags.split("quota=")[1].split("M")[0]) if "quota=" in flags else None
        config["mounts"] = [m for m in config["mounts"] if m["guest"] != guest]
        config["mounts"].append(dict(type="Bind", host=host, guest=guest, options=options,
           stat_virtualization="strict", host_permissions="private", follow_root_symlinks=False,
           quota_mib=quota))
if action == "start":
    if (base / "fail-start").exists():
        sys.exit(21)
    record.update(status="Running", active_config=config)
if action == "exec" and "python3" in args:
    import socket
    from unittest.mock import patch, Mock
    assert "--no-stdin" in args
    failure = (base / "probe-failure").read_text().strip() if (base / "probe-failure").exists() else ""
    def connect(address, timeout):
        if failure == f"{address[0]}:{address[1]}":
            return Mock()
        raise ConnectionRefusedError()
    # Execute the real guest probe, including the merged-output failure path.
    with patch.object(socket, "getaddrinfo", side_effect=None if failure == "DNS" else socket.gaierror()), \
         patch.object(socket, "create_connection", side_effect=connect), \
         patch.object(os, "getuid", return_value=1001), patch.object(os, "getgid", return_value=1002):
        try:
            exec(args[-1], {})
        except SystemExit as error:
            print(error)
            sys.exit(1)
if action == "exec" and (base / "fail-guest").exists():
    sys.exit(1)
if action == "rm":
    state.unlink()
    sys.exit(0)
state.write_text(json.dumps(record))
PY
chmod +x "$tmp"/{bin/agentbox,host/*,msb}
sudo() {
  if [[ $* == "-n /usr/local/lib/agentbox-guard" || $* == "-n $tmp/host/agentbox-guard" || $* == "-n $tmp/host/installed-guard" ]]; then
    [[ ! -e $tmp/no-guard ]]
    return
  fi
  [[ $1 == -n && $2 == -u && $3 == sandbox && $4 == -H ]] || return 1
  shift 4
  case $1 in
    bash) cat >/dev/null ;;
    test) [[ $* == "test -f $tmp/list" ]] ;;
    *) command "$@" ;;
  esac
}
nproc() { echo 8; }
export -f sudo nproc
box="$tmp/bin/agentbox"
reject() {
  if "$@" > "$tmp/out" 2>&1; then echo "Unexpected success: $*" >&2; exit 1; fi
}
new() { "$box" new video-job --input "$src" --output "$dst" "$@"; }
reject new --repo https://example.com
reject new --autostart yes
reject "$box" new video-job --input "$src"
reject new --input /data
reject new --output "$src"
reject new --input "$src/../input"
touch "$dst/.existing"
reject new
rm "$dst/.existing"
for dir in "$data/jobs" "$data/jobs/video" "$src" "$dst"; do
  chmod 755 "$dir"
  reject new
  chmod 700 "$dir"
done
mkdir -m 755 "$src/nested"
reject new
chmod 777 "$src/nested"
reject new
rmdir "$src/nested"
ln -s / "$src/link"
reject new
rm "$src/link"
ln "$src/file" "$data/hardlink"
reject new
rm "$data/hardlink"
! grep -q '^create ' "$tmp/calls" || exit 1
for target in DNS 1.1.1.1:443 192.168.1.1:80; do
  echo "$target" > "$tmp/probe-failure"
  : > "$tmp/calls"
  reject new
  grep -q "^offline preflight failed: .*$target" "$tmp/out"
  if grep -q 'import os, socket' "$tmp/out" || grep -q '^modify ' "$tmp/calls"; then exit 1; fi
  grep -q '^stop video-job' "$tmp/calls"
  "$box" delete video-job <<< video-job
done
rm "$tmp/probe-failure"
new --no-clone > "$tmp/info"
grep -q '# test worktree firstboot firstboot video-job' "$tmp/calls"
if grep -q '^cp ' "$tmp/calls"; then exit 1; fi
cp "$tmp/host/agentbox-folders" "$tmp/host/installed"
sed "s|^FOLDERS=.*|FOLDERS=$tmp/host/installed|" "$box" > "$tmp/bin/drift"
bash "$tmp/bin/drift" info video-job >/dev/null
echo '# changed' >> "$tmp/host/installed"
reject bash "$tmp/bin/drift" info video-job
grep -q 'install local folder protections' "$tmp/out"
cp "$tmp/host/agentbox-guard" "$tmp/host/installed-guard"
sed "s|^GUARD=.*|GUARD=$tmp/host/installed-guard|" "$box" > "$tmp/bin/guard-drift"
bash "$tmp/bin/guard-drift" info video-job >/dev/null
echo '# changed' >> "$tmp/host/installed-guard"
reject bash "$tmp/bin/guard-drift" info video-job
grep -q 'install local folder protections' "$tmp/out"
reject "$box" new another --input "$src" --output "$dst"
grep -q '/mnt/input (read-only)' "$tmp/info"
grep -q 'offline' "$tmp/info"
! grep -q 'Orca' "$tmp/info" || exit 1
"$box" run video-job echo 'hello world'
"$box" secure-path video-job
grep -q 'exec video-job -- runuser -u agent -- echo hello world' "$tmp/calls"
reject "$box" clone video-job https://example.com
reject "$box" install-antigravity video-job
reject "$box" backup video-job "$tmp/archive"
reject "$box" autostart video-job on
reject env SSH_ORIGINAL_COMMAND='serve video-job.sbx' SSH_CLIENT='test' "$tmp/host/msb-ssh-gate"
"$box" stop video-job
: > "$tmp/calls"
echo video-job > "$tmp/list"
reject bash "$tmp/sandbox-user/agentbox-autostart"
reject "$box" root video-job
reject "$box" secure-path video-job
for condition in online missing no-guard responder; do
  touch "$tmp/$condition"
  reject "$box" start video-job
  rm "$tmp/$condition"
done
mv "$src" "$src-old"
reject "$box" start video-job
ln -s "$src-old" "$src"
reject "$box" start video-job
rm "$src"
mkdir "$src"
reject "$box" start video-job
rmdir "$src"
mv "$src-old" "$src"
truncate -s 4G "$dst/full"
reject "$box" start video-job
rm "$dst/full"
if grep -Eq '^(start|exec|ssh) ' "$tmp/calls"; then exit 1; fi
touch "$tmp/fail-start" "$tmp/fail-stop"
reject "$box" start video-job
grep -q 'could not confirm stop of video-job: msb stop failed (exit 22)' "$tmp/out"
grep -qx 'agentbox-folders: msb start failed (exit 21)' "$tmp/out"
rm "$tmp/fail-start" "$tmp/fail-stop"
: > "$tmp/calls"
echo result > "$dst/result"
touch "$tmp/fail-guest"
reject "$box" start video-job
grep -q '^stop video-job' "$tmp/calls"
rm "$tmp/fail-guest"
"$box" start video-job
grep -q 'quota=4095M' "$tmp/calls"
"$box" delete video-job <<< video-job
grep -qx result "$dst/result"
grep -qx sample "$src/file"
mv "$dst/result" "$tmp/retained"
printf 'local video-job\n%s\n%s\nquit\n' "$src" "$dst" | "$tmp/bin/agentbox-menu" > "$tmp/menu"
grep -q '/mnt/output (read/write' "$tmp/menu"
echo PASS
