#!/bin/bash
# Build a fresh immutable template alongside the previous one, as the operator user.
#   ~/agent-sandbox/bin/build-template.sh [v3]
set -euo pipefail
V=${1:-v3}
[[ $V =~ ^v[0-9]+$ ]] || { echo "Expected a version like v2" >&2; exit 1; }
B=tmpl-build-$V
GROUP=tmpl-ubuntu-dev-$V
G=$(cd "$(dirname "$0")/../guest" && pwd)
TEMPLATES=/data/agent-sandbox/templates
OUT=$TEMPLATES/$GROUP.msb
DNS=/etc/agent-sandbox/public-dns
network=()
if [[ -f $DNS ]]; then network=(--dns-nameserver "$(<"$DNS")"); fi
msb() {
  case $1 in create|exec|cp) sudo -n /usr/local/lib/agentbox-guard || return 1;; esac
  sudo -n -u sandbox -H env MSB_BACKEND=local /home/sandbox/.microsandbox/bin/msb "$@"
}
created=0
cleanup() {
  local result=$?
  trap - EXIT
  if (( created )); then
    msb stop "$B" >/dev/null 2>&1 || true
    msb rm "$B" >/dev/null || echo "Check failed build VM $B manually" >&2
  fi
  rm -rf -- "$work"
  if [[ -n ${staging:-} ]]; then sudo -n -u sandbox rm -rf -- "$staging" || result=1; fi
  exit "$result"
}
put() {
  sudo -n -u sandbox tee "$stage-$1" < "$G/$1" >/dev/null
  msb cp "$stage-$1" "$B:/tmp/$1"
  sudo -n -u sandbox rm -f "$stage-$1"
}

sudo -n /usr/local/lib/agentbox-guard
[[ -w $TEMPLATES ]] || { echo "Cannot write to $TEMPLATES. Run unlock-data first."; exit 1; }
msb inspect "$B" >/dev/null 2>&1 && { echo "$B exists; inspect it first"; exit 1; }
if [[ -e $OUT || -e $OUT.sha256 ]] || msb snapshot inspect "$GROUP" >/dev/null 2>&1; then
  echo "$GROUP already exists. Choose a new version."
  exit 1
fi

work=$(mktemp -d "$TEMPLATES/.build.XXXXXXXX")
staging=
trap cleanup EXIT
staging=$(sudo -n -u sandbox mktemp -d /home/sandbox/.microsandbox/build.XXXXXXXX)
stage=$staging/$B
echo "== create build sandbox"
cpus=$(( $(nproc) - 2 ))
if (( cpus < 1 )); then cpus=1; elif (( cpus > 4 )); then cpus=4; fi
msb create --quiet --name "$B" --cpus "$cpus" --memory 4G --root-disk 20G --hostname "$B" --pull always "${network[@]}" ubuntu:26.04
created=1
for f in provision-root.sh install-agents.sh verify-codex.py install-antigravity.sh generalize.sh; do put "$f"; done
msb exec "$B" -- chmod 644 /tmp/verify-codex.py /tmp/install-agents.sh /tmp/install-antigravity.sh
echo "== provision (root)";   msb exec "$B" -- bash /tmp/provision-root.sh "$GROUP"
echo "== agents (agent)";    msb exec "$B" -- runuser -u agent -- bash -lc 'cd ~ && bash /tmp/install-agents.sh'
echo "== checks"
msb exec "$B" -- bash -c '! command -v sudo && echo "no sudo: ok" && id agent'
msb exec "$B" -- runuser -u agent -- bash -lc 'claude --version && codex --version && agy --version'
echo "== generalize"; msb exec "$B" -- bash /tmp/generalize.sh
wrappers=$(<"$G/agent-wrappers.sh")
msb exec "$B" --no-stdin -- /bin/bash -p -c "$wrappers"
msb exec "$B" --no-stdin -- bash -ec '
  for cli in claude codex agy; do
    test -x /usr/local/bin/"$cli"
    test ! -L /usr/local/bin/"$cli"
    test "$(stat -c %u:%a /usr/local/bin/"$cli")" = 0:755
    rc=0
    /usr/local/bin/"$cli" --version || rc=$?
    test "$rc" = 126
  done
'
msb stop "$B"
echo "== snapshot (immutable, with integrity record)"
msb snapshot create --sandbox "$B" --name "$V" --integrity --label role=template --label base=ubuntu-26.04 "$GROUP"
msb snapshot verify "$GROUP"
msb rm "$B"
created=0
echo "== export protected copy to $TEMPLATES"
msb snapshot export "$GROUP" --output "$stage.msb" >/dev/null
# The archive belongs to the operator user. Only sandbox can read the stage.
# shellcheck disable=SC2024
sudo -n -u sandbox cat "$stage.msb" > "$work/$GROUP.msb"
(cd "$work" && sha256sum "$GROUP.msb" > "$GROUP.msb.sha256")
chmod 444 "$work/$GROUP.msb" "$work/$GROUP.msb.sha256"
printf '%s\n' "$GROUP" > "$work/current"
chmod 644 "$work/current"
# Publish only complete files on the same filesystem, without clobbering older builds.
ln -T "$work/$GROUP.msb" "$OUT"
if ! ln -T "$work/$GROUP.msb.sha256" "$OUT.sha256"; then
  rm -f -- "$OUT"
  exit 1
fi
mv -T "$work/current" "$TEMPLATES/current"
echo "== template ready: $GROUP:$V"; msb snapshot list "$GROUP"
