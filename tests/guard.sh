#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export tmp
sed -e 's/pwd.getpwnam("sandbox").pw_uid/1234/' \
  -e "s|/usr/bin/systemctl|$tmp/unit|;s|/usr/sbin/nft|$tmp/nft|;s|/etc/agent-sandbox/public-dns|$tmp/dns|" \
  host/agentbox-guard > "$tmp/check"
cat > "$tmp/unit" <<'STUB'
#!/bin/bash
[[ $* == 'is-active -q sandbox-guard.service' && -e $tmp/active ]]
STUB
cat > "$tmp/nft" <<'STUB'
#!/bin/bash
[[ $* == "-j -s -n list table inet sandbox_guard" ]] && cat "$tmp/table"
STUB
chmod +x "$tmp/unit" "$tmp/nft" "$tmp/check"
if "$tmp/check"; then exit 1; fi
touch "$tmp/active"
if "$tmp/check"; then exit 1; fi
echo '{}' > "$tmp/table"
if "$tmp/check"; then exit 1; fi
cp tests/guard.json "$tmp/table"
"$tmp/check"
if "$tmp/check" foo; then exit 1; fi
for change in '.nftables[2].chain.prio=1' '.nftables[4].set.elem |= .[1:]' \
              '.nftables[5].rule.expr[0].match.right=999' \
              '.nftables[6].rule.expr[1].match.right=54' \
              '.nftables += [.nftables[6]]' '.nftables[8:] |= reverse' \
              '.nftables[1].table.flags=["dormant"]'; do
  jq "$change" tests/guard.json > "$tmp/table"
  if "$tmp/check"; then exit 1; fi
done
cp tests/guard.json "$tmp/table"
touch "$tmp/dns"
if "$tmp/check"; then exit 1; fi
jq 'del(.nftables[6:8])' tests/guard.json > "$tmp/table"
"$tmp/check"
rm "$tmp/dns"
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
