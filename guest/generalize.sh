# Runs INSIDE the template build sandbox as root, last step before snapshot.
set -eu
for h in /root /home/agent; do
  rm -rf "$h"/.claude.json* "$h"/.claude/projects "$h"/.claude/sessions "$h"/.claude/todos \
         "$h"/.claude/shell-snapshots "$h"/.claude/statsig "$h"/.claude/.credentials.json \
         "$h"/.codex/auth.json "$h"/.codex/sessions "$h"/.codex/history.jsonl "$h"/.codex/log \
         "$h"/.gemini \
         "$h"/.config/gh "$h"/.git-credentials "$h"/.bash_history "$h"/.lesshst "$h"/.viminfo \
         "$h"/.python_history "$h"/.node_repl_history "$h"/.npm/_cacache "$h"/.cache "$h"/.wget-hsts \
         "$h"/.ssh "$h"/marker.txt "$h"/m2.txt "$h"/bg*-done.txt
done
: > /etc/machine-id; rm -f /var/lib/dbus/machine-id
rm -f /etc/ssh/ssh_host_* 2>/dev/null || true
apt-get clean; rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*
find /var/log -type f -exec truncate -s0 {} + 2>/dev/null || true
echo "GENERALIZED=$(date -u +%FT%TZ)" >> /etc/devvm-release
sync; echo generalize-ok
