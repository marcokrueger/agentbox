#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp host/sandbox-guard.nft "$tmp"
sed "s|^dir=.*|dir=$tmp/etc|" host/install-guard-rules.sh > "$tmp/setup"
nft() { [[ $1 == -c && $2 == -f && -s $3 && ! -e $tmp/error ]]; }
export tmp
export -f nft
bash "$tmp/setup"
dest=$tmp/etc/sandbox-guard.nft
cmp "$dest" host/sandbox-guard.nft
for ip in 127.0.0.53 192.168.1.1 100.64.1.1 garbage; do
  echo "$ip" > "$tmp/etc/public-dns"
  if bash "$tmp/setup"; then exit 1; fi
  cmp "$dest" host/sandbox-guard.nft
done
echo 1.1.1.1 > "$tmp/etc/public-dns"
touch "$tmp/error"
if bash "$tmp/setup"; then exit 1; fi
cmp "$dest" host/sandbox-guard.nft
rm "$tmp/error"
bash "$tmp/setup"
if grep -q 'dport 53 accept' "$dest"; then exit 1; fi
grep -q 'ip daddr @blocked4 counter drop' "$dest"
rm "$tmp/etc/public-dns"
bash "$tmp/setup"
cmp "$dest" host/sandbox-guard.nft
echo PASS
