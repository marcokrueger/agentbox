#!/bin/bash
# Exercise real EUID checks in a private user namespace where available.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/cli" "$tmp/bin"
sed "s|/usr/local/bin|$tmp/bin|g;s|/home/agent/.local/bin|$tmp/cli|g" guest/agent-wrappers.sh > "$tmp/setup"
for cli in claude codex agy; do
  printf '#!/bin/sh\necho "$1"\n' > "$tmp/cli/$cli"
  chmod +x "$tmp/cli/$cli"
  ln -s "$tmp/cli/$cli" "$tmp/bin/$cli"
done
ln -sfT "$tmp/missing" "$tmp/bin/agy"
root=()
if (( EUID != 0 )); then
  if ! unshare -Ur true 2>/dev/null; then
    echo 'SKIP wrapper test (needs user namespaces or root)'
    exit 0
  fi
  root=(unshare -Ur)
fi
"${root[@]}" bash "$tmp/setup"
"${root[@]}" bash "$tmp/setup"
for cli in claude codex agy; do
  path=$tmp/bin/$cli
  [[ -f $path && ! -L $path ]]
  rc=0
  "${root[@]}" "$path" --version || rc=$?
  [[ $rc == 126 ]]
  if (( EUID != 0 )); then [[ $("$path" 'hello world') == 'hello world' ]]; fi
done
echo PASS
