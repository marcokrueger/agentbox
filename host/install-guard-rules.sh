#!/bin/bash
# Stage 1 and explicit DNS policy changes. Compile before replacing the rules.
set -euo pipefail
cd "$(dirname "$0")"
dir=/etc/agent-sandbox
install -d -m 755 "$dir"
rules=$(mktemp "$dir/.guard.XXXXXXXX")
trap 'rm -f -- "$rules"' EXIT
if [[ -e $dir/public-dns ]]; then
  python3 -I - "$dir/public-dns" <<'PY'
import ipaddress, pathlib, sys
try:
    ip = ipaddress.IPv4Address(pathlib.Path(sys.argv[1]).read_text().removesuffix("\n"))
    if not ip.is_global or ip.is_multicast:
        raise ValueError()
except ValueError:
    sys.exit("public-dns must contain one public IPv4 resolver address")
PY
  sed '/ip daddr 127\.0\.0\.53 .* dport 53 accept/d' sandbox-guard.nft > "$rules"
  echo "Blocking the host DNS stub for sandbox. Existing VMs using the stub will lose DNS."
else
  cp sandbox-guard.nft "$rules"
fi
nft -c -f "$rules"
chmod 644 "$rules"
mv -T "$rules" "$dir/sandbox-guard.nft"
