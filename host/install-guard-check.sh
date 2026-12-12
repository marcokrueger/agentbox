#!/bin/bash
# Called by stage 1 and by upgrades. Do not grant general nft or systemctl access.
set -euo pipefail
OPERATOR=${AGENTBOX_OPERATOR:-${SUDO_USER:-}}
[[ $OPERATOR =~ ^[a-z_][a-z0-9_-]{0,31}$ && $OPERATOR != root && $OPERATOR != sandbox ]] &&
  id -u "$OPERATOR" >/dev/null 2>&1 ||
  { echo "Run with sudo as the operator user or set AGENTBOX_OPERATOR=USER" >&2; exit 1; }
cd "$(dirname "$0")"
install -D -o root -g root -m 755 agentbox-guard /usr/local/lib/agentbox-guard
rule=$(mktemp /etc/sudoers.d/.agentbox-guard.XXXXXXXX)
trap 'rm -f -- "$rule"' EXIT
printf '%s,sandbox ALL=(root) NOPASSWD: /usr/local/lib/agentbox-guard ""\n' "$OPERATOR" > "$rule"
chmod 440 "$rule"
visudo -cf "$rule" >/dev/null
mv -T "$rule" /etc/sudoers.d/agentbox-guard
