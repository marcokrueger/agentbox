#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export tmp
sed "s|/usr/bin/id -u sandbox|echo 1005|;s|/usr/bin/systemctl|$tmp/unit|;s|/usr/sbin/nft|$tmp/nft|;s|/etc/agent-sandbox/public-dns|$tmp/dns|" host/agentbox-guard > "$tmp/check"
cat > "$tmp/unit" <<'STUB'
#!/bin/bash
[[ $* == 'is-active -q sandbox-guard.service' && -e $tmp/active ]]
STUB
cat > "$tmp/nft" <<'STUB'
#!/bin/bash
[[ $* == "-s list table inet sandbox_guard" ]] && cat "$tmp/table"
STUB
chmod +x "$tmp/unit" "$tmp/nft" "$tmp/check"
if "$tmp/check"; then exit 1; fi
touch "$tmp/active"
if "$tmp/check"; then exit 1; fi
echo 'table inet sandbox_guard {}' > "$tmp/table"
if "$tmp/check"; then exit 1; fi
sed 's/skuid "sandbox"/skuid 1004/' host/sandbox-guard.nft > "$tmp/table"
if "$tmp/check"; then exit 1; fi
sed -i 's/skuid 1004/skuid 1005/' "$tmp/table"
"$tmp/check"
touch "$tmp/dns"
if "$tmp/check"; then exit 1; fi
sed -i '/dport 53 accept/d' "$tmp/table"
"$tmp/check"
rm "$tmp/dns"
sed -i 's|192.168.0.0/16||' "$tmp/table"
if "$tmp/check"; then exit 1; fi
sed 's/skuid "sandbox"/skuid 1005/' host/sandbox-guard.nft > "$tmp/table"
if "$tmp/check" foo; then exit 1; fi
# A direct autostart or laptop SSH attempt must fail before invoking msb.
sudo() { [[ $* == '-n /usr/local/lib/agentbox-guard' ]] && "$tmp/check"; }
export -f sudo
sed "s|^LIST=.*|LIST=$tmp/list; MSB=$tmp/msb|" sandbox-user/agentbox-autostart > "$tmp/autostart"
sed "s|/home/sandbox/.microsandbox/bin/msb|$tmp/msb|g" host/msb-ssh-gate > "$tmp/gate"
printf '#!/bin/bash\ntouch "$tmp/called"\n' > "$tmp/msb"
chmod +x "$tmp/msb"
echo demo > "$tmp/list"
rm "$tmp/active"
if bash "$tmp/autostart" start; then exit 1; fi
if SSH_ORIGINAL_COMMAND='serve demo.sbx' bash "$tmp/gate"; then exit 1; fi
[[ ! -e $tmp/called ]]
bash "$tmp/autostart" stop
[[ -e $tmp/called ]]
echo PASS
