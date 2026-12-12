#!/bin/bash
# Stage 1: local host setup. Review, then: sudo bash host/setup-stage1.sh
# Changes:
#  1. new host user "sandbox" (no password, sudo only for the guard check), member of "kvm"
#  2. lingering for "sandbox" (its systemd user services survive logout / start at boot)
#  3. /etc/sudoers.d/agentbox-sandbox: operator user may run commands AS "sandbox"
#  4. nftables table inet sandbox_guard + sandbox-guard.service (affects only traffic from uid sandbox)
# Does NOT touch: sshd, UFW, Docker, libvirt, Tailscale, other users or other nft tables.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
OPERATOR=${AGENTBOX_OPERATOR:-${SUDO_USER:-}}
[[ $OPERATOR =~ ^[a-z_][a-z0-9_-]{0,31}$ && $OPERATOR != root && $OPERATOR != sandbox ]] &&
  id -u "$OPERATOR" >/dev/null 2>&1 ||
  { echo "Run with sudo as the operator user or set AGENTBOX_OPERATOR=USER" >&2; exit 1; }
SRC=$(cd "$(dirname "$0")" && pwd)

# 1+2 user
if ! id sandbox >/dev/null 2>&1; then
  useradd --create-home --shell /bin/bash --comment "microsandbox coding agents" --user-group sandbox
  passwd -l sandbox >/dev/null
fi
usermod -aG kvm sandbox
chmod 750 /home/sandbox
loginctl enable-linger sandbox

# 3 sudoers
rule=$(mktemp /etc/sudoers.d/.agentbox-sandbox.XXXXXXXX)
trap 'rm -f -- "$rule"' EXIT
printf '%s ALL=(sandbox) NOPASSWD: ALL\n' "$OPERATOR" > "$rule"
chmod 440 "$rule"
visudo -cf "$rule" >/dev/null && mv -T "$rule" /etc/sudoers.d/agentbox-sandbox

AGENTBOX_OPERATOR="$OPERATOR" bash "$SRC/install-guard-check.sh"

# 4 guard
bash "$SRC/install-guard-rules.sh"
install -m 644 "$SRC/sandbox-guard.service" /etc/systemd/system/sandbox-guard.service
systemctl daemon-reload
systemctl enable sandbox-guard.service
systemctl restart sandbox-guard.service

echo "--- result"; id sandbox; nft list table inet sandbox_guard >/dev/null && echo "sandbox_guard loaded"; nft list tables
echo "Stage 1 done."
